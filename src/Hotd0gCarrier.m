/*
 * MusicImporter - Pure-Foundation bookmark binary helpers & FPCarrier fallback
 * Copyright (C) 2026 Katuneko (GPL-3.0)
 *
 * Adapted from hotd0g (by Simon Münch / lostfnm) and ForceDuoApp's local `.carrier`
 * fallback pattern (https://github.com/34306/ForceDuoApp, GPL-3.0).
 */

#import "Hotd0gCarrier.h"
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static NSString *const kHDCloudDocsParentPath = @"/private/var/mobile/Library/Mobile Documents";
static NSString *const kHDCloudDocsPath = @"/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs";
static NSString *const kHDSyntheticZeroBlob32Base64 = @"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";

@implementation HDCarrierResult
@synthesize bookmarkData = _bookmarkData;
@synthesize blob = _blob;
@synthesize domain = _domain;
@synthesize source = _source;
@synthesize carrierFilePath = _carrierFilePath;
@synthesize errorMessage = _errorMessage;
@synthesize errorDomain = _errorDomain;
@synthesize errorCode = _errorCode;
@end

#pragma mark - Pure C Growable Byte Buffer

typedef struct {
    uint8_t *data;
    size_t len;
    size_t cap;
} HDByteBuf;

static BOOL HDBufReserve(HDByteBuf *b, size_t extra) {
    if (b->len + extra <= b->cap) return YES;
    size_t newCap = b->cap ? b->cap * 2 : 512;
    while (newCap < b->len + extra) {
        if (newCap > SIZE_MAX / 2) return NO;
        newCap *= 2;
    }
    uint8_t *p = (uint8_t *)realloc(b->data, newCap);
    if (!p) return NO;
    b->data = p;
    b->cap = newCap;
    return YES;
}

static BOOL HDBufAppend(HDByteBuf *b, const void *bytes, size_t n) {
    if (!HDBufReserve(b, n)) return NO;
    if (n > 0 && bytes) memcpy(b->data + b->len, bytes, n);
    b->len += n;
    return YES;
}

static BOOL HDBufAppendU32LE(HDByteBuf *b, uint32_t v) {
    uint8_t le[4] = {
        (uint8_t)(v & 0xFFu),
        (uint8_t)((v >> 8) & 0xFFu),
        (uint8_t)((v >> 16) & 0xFFu),
        (uint8_t)((v >> 24) & 0xFFu)
    };
    return HDBufAppend(b, le, 4);
}

static void HDBufWriteU32LE(HDByteBuf *b, size_t off, uint32_t v) {
    if (off + 4 > b->len) return;
    b->data[off + 0] = (uint8_t)(v & 0xFFu);
    b->data[off + 1] = (uint8_t)((v >> 8) & 0xFFu);
    b->data[off + 2] = (uint8_t)((v >> 16) & 0xFFu);
    b->data[off + 3] = (uint8_t)((v >> 24) & 0xFFu);
}

static BOOL HDBufPad4(HDByteBuf *b) {
    uint8_t z = 0;
    while (b->len % 4) {
        if (!HDBufAppend(b, &z, 1)) return NO;
    }
    return YES;
}

#pragma mark - Bookmark Binary Structure Helpers

uint32_t HDBMRead32(NSData * _Nullable d, NSUInteger off, BOOL *ok) {
    if (!d || off + 4 > d.length) {
        if (ok) *ok = NO;
        return 0;
    }
    const uint8_t *p = (const uint8_t *)d.bytes + off;
    return ((uint32_t)p[0])
         | ((uint32_t)p[1] << 8)
         | ((uint32_t)p[2] << 16)
         | ((uint32_t)p[3] << 24);
}

static uint32_t HDBMKeyOffset(NSData *bm, NSUInteger hdr, uint32_t key) {
    BOOL ok = YES;
    uint32_t tocOff = HDBMRead32(bm, hdr, &ok);
    int guard = 0;
    while (tocOff && ok && guard++ < 8) {
        NSUInteger t = hdr + tocOff;
        uint32_t next  = HDBMRead32(bm, t + 12, &ok);
        uint32_t count = HDBMRead32(bm, t + 16, &ok);
        if (!ok || count > 256) break;
        for (uint32_t i = 0; i < count; i++) {
            NSUInteger e = t + 20 + i * 12;
            uint32_t k = HDBMRead32(bm, e, &ok);
            uint32_t o = HDBMRead32(bm, e + 4, &ok);
            if (!ok) break;
            if (k == key) return o;
        }
        tocOff = next;
    }
    return UINT32_MAX;
}

static uint32_t HDBMAppend(HDByteBuf *body, uint32_t type, const void *data, uint32_t len, BOOL *bad) {
    if (!HDBufPad4(body)) { *bad = YES; return 0; }
    uint32_t off = (uint32_t)body->len;
    if (!HDBufAppendU32LE(body, len) ||
        !HDBufAppendU32LE(body, type) ||
        (len > 0 && !HDBufAppend(body, data, len)) ||
        !HDBufPad4(body)) {
        *bad = YES;
        return 0;
    }
    return off;
}

static uint32_t HDBMEmit(NSData *src,
                         NSUInteger hdr,
                         uint32_t oldOff,
                         HDByteBuf *body,
                         NSMutableDictionary *memo,
                         uint32_t leafOldOff,
                         NSData * _Nullable leafReplacement,
                         uint32_t leafType,
                         BOOL *bad) {
    if (*bad) return 0;
    if (oldOff == leafOldOff && leafReplacement) {
        return HDBMAppend(body, leafType, leafReplacement.bytes, (uint32_t)leafReplacement.length, bad);
    }
    NSNumber *oldKey = [NSNumber numberWithUnsignedLongLong:oldOff];
    NSNumber *seen = [memo objectForKey:oldKey];
    if (seen) return (uint32_t)[seen unsignedLongLongValue];

    BOOL ok = YES;
    NSUInteger base = hdr + oldOff;
    uint32_t len  = HDBMRead32(src, base, &ok);
    uint32_t type = HDBMRead32(src, base + 4, &ok);
    if (!ok || base + 8 + len > src.length) {
        *bad = YES;
        return 0;
    }

    uint32_t newOff = 0;
    if (type == 0x0601) {
        NSMutableArray *children = [NSMutableArray array];
        for (uint32_t i = 0; i + 4 <= len; i += 4) {
            uint32_t c = HDBMRead32(src, base + 8 + i, &ok);
            if (!ok) { *bad = YES; return 0; }
            uint32_t emitted = HDBMEmit(src, hdr, c, body, memo, leafOldOff, leafReplacement, leafType, bad);
            if (*bad) return 0;
            [children addObject:[NSNumber numberWithUnsignedLongLong:emitted]];
        }
        HDByteBuf offs = { NULL, 0, 0 };
        for (NSNumber *n in children) {
            if (!HDBufAppendU32LE(&offs, (uint32_t)[n unsignedLongLongValue])) {
                free(offs.data);
                *bad = YES;
                return 0;
            }
        }
        newOff = HDBMAppend(body, 0x0601, offs.data, (uint32_t)offs.len, bad);
        free(offs.data);
    } else {
        const uint8_t *srcBytes = (const uint8_t *)src.bytes;
        newOff = HDBMAppend(body, type, srcBytes + base + 8, len, bad);
    }
    [memo setObject:[NSNumber numberWithUnsignedLongLong:newOff] forKey:oldKey];
    return newOff;
}

NSData * _Nullable HDBMRecordFor(NSData * _Nullable bm, uint32_t key, uint32_t * _Nullable outType) {
    if (!bm.length) return nil;
    BOOL ok = YES;
    uint32_t hdr = HDBMRead32(bm, 12, &ok);
    if (!ok) return nil;
    uint32_t off = HDBMKeyOffset(bm, hdr, key);
    if (off == UINT32_MAX) return nil;
    NSUInteger base = hdr + off;
    uint32_t len  = HDBMRead32(bm, base, &ok);
    uint32_t type = HDBMRead32(bm, base + 4, &ok);
    if (!ok || base + 8 + len > bm.length) return nil;
    if (outType) *outType = type;
    const uint8_t *p = (const uint8_t *)bm.bytes;
    return [NSData dataWithBytes:(p + base + 8) length:len];
}

NSData * _Nullable HDRebuildBookmarkWithKey(NSData * _Nullable src,
                                            uint32_t key,
                                            NSData * _Nullable newRec,
                                            uint32_t newType,
                                            BOOL drop,
                                            NSString * _Nullable * _Nullable outErr) {
    if (!src.length) {
        if (outErr) *outErr = @"empty bookmark";
        return nil;
    }
    BOOL ok = YES;
    uint32_t hdr = HDBMRead32(src, 12, &ok);
    if (!ok || hdr < 16 || hdr > src.length) {
        if (outErr) *outErr = @"bad header";
        return nil;
    }
    uint32_t targetOff = HDBMKeyOffset(src, hdr, key);
    if (targetOff == UINT32_MAX && drop) {
        if (outErr) *outErr = [NSString stringWithFormat:@"key 0x%04x absent", key];
        return nil;
    }

    NSMutableArray *tocIDs = [NSMutableArray array];
    NSMutableArray *tocEntries = [NSMutableArray array];
    uint32_t tocOff = HDBMRead32(src, hdr, &ok);
    int guard = 0;
    while (tocOff && ok && guard++ < 8) {
        NSUInteger t = hdr + tocOff;
        uint32_t tid   = HDBMRead32(src, t + 8, &ok);
        uint32_t next  = HDBMRead32(src, t + 12, &ok);
        uint32_t count = HDBMRead32(src, t + 16, &ok);
        if (!ok || count > 256) {
            if (outErr) *outErr = @"bad TOC";
            return nil;
        }
        NSMutableArray *ents = [NSMutableArray array];
        for (uint32_t i = 0; i < count; i++) {
            NSUInteger e = t + 20 + i * 12;
            uint32_t k = HDBMRead32(src, e, &ok);
            uint32_t o = HDBMRead32(src, e + 4, &ok);
            if (!ok) {
                if (outErr) *outErr = @"bad TOC entry";
                return nil;
            }
            if (drop && k == key) continue;
            [ents addObject:@[ [NSNumber numberWithUnsignedLongLong:k], [NSNumber numberWithUnsignedLongLong:o] ]];
        }
        [tocIDs addObject:[NSNumber numberWithUnsignedLongLong:tid]];
        [tocEntries addObject:ents];
        tocOff = next;
    }
    if (!tocIDs.count) {
        if (outErr) *outErr = @"no TOC";
        return nil;
    }
    if (targetOff == UINT32_MAX && newRec) {
        NSMutableArray *primary = [tocEntries objectAtIndex:0];
        if (primary.count >= 256) {
            if (outErr) *outErr = @"primary TOC full";
            return nil;
        }
        [primary addObject:@[ [NSNumber numberWithUnsignedLongLong:key], [NSNumber numberWithUnsignedLongLong:UINT32_MAX] ]];
    }

    HDByteBuf body = { NULL, 0, 0 };
    if (!HDBufAppendU32LE(&body, 0)) {
        free(body.data);
        return nil;
    }
    NSMutableDictionary *memo = [NSMutableDictionary dictionary];
    BOOL bad = NO;
    NSMutableArray *newEntries = [NSMutableArray array];
    for (NSArray *ents in tocEntries) {
        NSMutableArray *ne = [NSMutableArray array];
        for (NSArray *kv in ents) {
            uint32_t k = (uint32_t)[[kv objectAtIndex:0] unsignedLongLongValue];
            uint32_t o = (uint32_t)[[kv objectAtIndex:1] unsignedLongLongValue];
            uint32_t n = HDBMEmit(src, hdr, o, &body, memo,
                                  newRec ? targetOff : UINT32_MAX, newRec, newType, &bad);
            if (bad) {
                free(body.data);
                if (outErr) *outErr = @"record walk failed";
                return nil;
            }
            [ne addObject:@[ [NSNumber numberWithUnsignedLongLong:k], [NSNumber numberWithUnsignedLongLong:n] ]];
        }
        [newEntries addObject:ne];
    }

    NSMutableArray *tocOffsets = [NSMutableArray array];
    for (NSUInteger i = 0; i < newEntries.count; i++) {
        if (!HDBufPad4(&body)) { free(body.data); return nil; }
        [tocOffsets addObject:[NSNumber numberWithUnsignedLongLong:body.len]];
        NSArray *ne = [newEntries objectAtIndex:i];
        uint32_t count = (uint32_t)ne.count;
        uint32_t size = 20 + count * 12 - 8;
        uint32_t magic = 0xfffffffe;
        uint32_t tid = (uint32_t)[[tocIDs objectAtIndex:i] unsignedLongLongValue];
        if (!HDBufAppendU32LE(&body, size) ||
            !HDBufAppendU32LE(&body, magic) ||
            !HDBufAppendU32LE(&body, tid) ||
            !HDBufAppendU32LE(&body, 0) ||
            !HDBufAppendU32LE(&body, count)) {
            free(body.data);
            return nil;
        }
        for (NSArray *kv in ne) {
            if (!HDBufAppendU32LE(&body, (uint32_t)[[kv objectAtIndex:0] unsignedLongLongValue]) ||
                !HDBufAppendU32LE(&body, (uint32_t)[[kv objectAtIndex:1] unsignedLongLongValue]) ||
                !HDBufAppendU32LE(&body, 0)) {
                free(body.data);
                return nil;
            }
        }
    }

    for (NSUInteger i = 0; i + 1 < tocOffsets.count; i++) {
        uint32_t off = (uint32_t)[[tocOffsets objectAtIndex:i] unsignedLongLongValue];
        uint32_t nextOff = (uint32_t)[[tocOffsets objectAtIndex:i + 1] unsignedLongLongValue];
        HDBufWriteU32LE(&body, off + 12, nextOff);
    }
    uint32_t firstTOC = (uint32_t)[[tocOffsets objectAtIndex:0] unsignedLongLongValue];
    HDBufWriteU32LE(&body, 0, firstTOC);

    HDByteBuf out = { NULL, 0, 0 };
    if (!HDBufAppend(&out, src.bytes, hdr) || !HDBufAppend(&out, body.data, body.len)) {
        free(body.data);
        free(out.data);
        return nil;
    }
    free(body.data);
    HDBufWriteU32LE(&out, 4, (uint32_t)out.len);

    NSData *resData = [NSData dataWithBytes:out.data length:(NSUInteger)out.len];
    free(out.data);
    return resData;
}

#pragma mark - Carrier Resolution (CloudDocs -> Documents/.carrier fallback)

static BOOL HDExtractFPIDComponents(NSData *bm, NSString **outFPID, NSString **outBlob, NSString **outDomain) {
    NSData *rec = HDBMRecordFor(bm, 0x2070, NULL);
    NSString *fpid = rec.length ? [[NSString alloc] initWithBytes:rec.bytes length:rec.length encoding:NSUTF8StringEncoding] : nil;
    if (outFPID) *outFPID = fpid;
    if (!fpid.length) return NO;
    NSArray<NSString *> *parts = [fpid componentsSeparatedByString:@"/"];
    if (parts.count < 4) return NO;
    NSString *blob = [parts objectAtIndex:1];
    NSString *dom = [parts objectAtIndex:3];
    if (!blob.length) return NO;
    if (outBlob) *outBlob = blob;
    if (outDomain) *outDomain = dom ?: @"";
    return YES;
}

static BOOL HDEnsureEmptyFileAtPath(NSString *path, NSString **outErr) {
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:path]) return YES;
    int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) {
        if (outErr) *outErr = [NSString stringWithFormat:@"create %@ errno=%d (%s)", path, errno, strerror(errno)];
        return NO;
    }
    close(fd);
    return YES;
}

@implementation HDCarrierResolver

+ (nullable HDCarrierResult *)resolveCarrierWithCloudDocsGrantBlock:(nullable HDCarrierGrantBlock)grantBlock
                                                      bookmarkBlock:(HDCarrierBookmarkBlock)bookmarkBlock
                                                 documentsDirectory:(nullable NSString *)documentsDir
                                                           logBlock:(nullable HDCarrierLogBlock)logBlock
                                                     outLastFailure:(HDCarrierResult * _Nullable * _Nullable)outFailure {
    if (outFailure) *outFailure = nil;

    // 1. Primary path: iCloud Drive (com~apple~CloudDocs) - identical to original hotd0g behavior.
    NSDictionary *grantRes = grantBlock ? grantBlock(kHDCloudDocsParentPath) : nil;
    NSString *cloudBMErr = nil;
    NSData *cloudBM = bookmarkBlock ? bookmarkBlock(kHDCloudDocsPath, &cloudBMErr) : nil;

    NSString *cloudFPID = nil;
    NSString *cloudBlob = nil;
    NSString *cloudDom = nil;
    if (cloudBM.length > 0 && HDExtractFPIDComponents(cloudBM, &cloudFPID, &cloudBlob, &cloudDom)) {
        HDCarrierResult *res = [[HDCarrierResult alloc] init];
        res.bookmarkData = cloudBM;
        res.blob = cloudBlob;
        res.domain = cloudDom;
        res.source = @"iCloud Drive";
        res.carrierFilePath = kHDCloudDocsPath;
        if (logBlock) {
            logBlock([NSString stringWithFormat:@"FPCarrier: using iCloud Drive carrier (%luB)",
                      (unsigned long)cloudBM.length]);
        }
        return res;
    }

    NSString *cloudErrSummary = cloudBM.length
        ? [NSString stringWithFormat:@"carrier fpid malformed (grantOk=%@ err=%@)",
           [grantRes objectForKey:@"ok"] ?: @"NO", [grantRes objectForKey:@"error"] ?: @"none"]
        : [NSString stringWithFormat:@"bookmark=%@ grantOk=%@ grantErr=%@ attempts=%@",
           cloudBMErr ?: @"?",
           [grantRes objectForKey:@"ok"] ?: @"NO",
           [grantRes objectForKey:@"error"] ?: @"none",
           [grantRes objectForKey:@"attempts"] ?: @"-"];
    NSString *cloudErrDomain = [grantRes objectForKey:@"errorDomain"] ?: @"";
    NSInteger cloudErrCode = (NSInteger)[[grantRes objectForKey:@"errorCode"] longLongValue];

    // 2. Fallback (only when CloudDocs failed): hidden `.carrier` file inside app Documents/.
    NSString *docs = documentsDir.length
        ? documentsDir
        : [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];

    NSString *localErr = nil;
    if (docs.length) {
        NSError *dirErr = nil;
        if (![[NSFileManager defaultManager] createDirectoryAtPath:docs
                                       withIntermediateDirectories:YES
                                                        attributes:nil
                                                             error:&dirErr]) {
            localErr = dirErr.localizedDescription ?: @"Documents dir creation failed";
        } else {
            NSString *carrierFile = [docs stringByAppendingPathComponent:@".carrier"];
            NSString *createErr = nil;
            if (!HDEnsureEmptyFileAtPath(carrierFile, &createErr)) {
                localErr = createErr;
            } else {
                NSString *bmErr = nil;
                NSData *lb = bookmarkBlock ? bookmarkBlock(carrierFile, &bmErr) : nil;
                if (lb.length > 0) {
                    // Strip embedded sandbox extension and local path records (ForceDuoApp pattern).
                    const uint32_t kStripKeys[4] = { 0xf080, 0xc001, 0xc011, 0xc012 };
                    for (int i = 0; i < 4; i++) {
                        NSData *trimmed = HDRebuildBookmarkWithKey(lb, kStripKeys[i], nil, 0, YES, NULL);
                        if (trimmed.length > 0) {
                            lb = trimmed;
                        }
                    }

                    NSString *lid = nil;
                    NSString *lBlob = nil;
                    NSString *lDom = nil;
                    BOOL hasFP = HDExtractFPIDComponents(lb, &lid, &lBlob, &lDom);
                    NSString *chosenBlob = hasFP ? lBlob : kHDSyntheticZeroBlob32Base64;
                    NSString *chosenDom = hasFP ? lDom : @"";
                    NSString *srcLabel = hasFP
                        ? @"own Documents/.carrier (fp id)"
                        : @"own Documents/.carrier (synthetic id)";

                    HDCarrierResult *res = [[HDCarrierResult alloc] init];
                    res.bookmarkData = lb;
                    res.blob = chosenBlob;
                    res.domain = chosenDom;
                    res.source = srcLabel;
                    res.carrierFilePath = carrierFile;
                    if (logBlock) {
                        logBlock([NSString stringWithFormat:@"FPCarrier: CloudDocs unavailable (%@); using local fallback %@ (%luB fpid=%@)",
                                  cloudErrSummary, srcLabel, (unsigned long)lb.length, lid ?: @"none"]);
                    }
                    return res;
                }
                localErr = bmErr ?: @"empty .carrier bookmark";
            }
        }
    } else {
        localErr = @"Documents directory unavailable";
    }

    NSString *combinedErr = [NSString stringWithFormat:@"cloud=(%@) local=(%@)",
                             cloudErrSummary, localErr ?: @"unknown"];
    if (logBlock) {
        logBlock([NSString stringWithFormat:@"FPCarrier failed: %@", combinedErr]);
    }
    if (outFailure) {
        HDCarrierResult *fail = [[HDCarrierResult alloc] init];
        fail.source = @"none";
        fail.errorMessage = combinedErr;
        fail.errorDomain = cloudErrDomain;
        fail.errorCode = cloudErrCode;
        *outFailure = fail;
    }
    return nil;
}

@end
