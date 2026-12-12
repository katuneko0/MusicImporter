/*
 * MusicImporter - Provisioning profile & SecTask signing detector (Foundation only)
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import "MISigningDetector.h"
#include <dlfcn.h>
#include <string.h>

@implementation MISigningInfo
@synthesize signingType = _signingType;
@synthesize signingLabel = _signingLabel;
@synthesize detailSummary = _detailSummary;
@synthesize hasEmbeddedProfile = _hasEmbeddedProfile;
@synthesize hasProvisionedDevices = _hasProvisionedDevices;
@synthesize provisionsAllDevices = _provisionsAllDevices;
@synthesize hasGetTaskAllowKey = _hasGetTaskAllowKey;
@synthesize getTaskAllowValue = _getTaskAllowValue;
@synthesize applicationIdentifier = _applicationIdentifier;
@synthesize teamIdentifier = _teamIdentifier;
@synthesize profileName = _profileName;
@synthesize expirationDate = _expirationDate;
@end

static const uint8_t *MIFindBytes(const uint8_t *haystack, size_t hlen, const char *needle, size_t nlen) {
    if (!haystack || !needle || nlen == 0 || hlen < nlen) return NULL;
    for (size_t i = 0; i <= hlen - nlen; i++) {
        if (memcmp(haystack + i, needle, nlen) == 0) {
            return haystack + i;
        }
    }
    return NULL;
}

@implementation MISigningDetector

+ (nullable NSDictionary *)parseMobileProvisionData:(nullable NSData *)rawData {
    if (!rawData.length) return nil;
    const uint8_t *bytes = (const uint8_t *)rawData.bytes;
    size_t len = (size_t)rawData.length;

    const char *plistEndTag = "</plist>";
    const uint8_t *endPtr = MIFindBytes(bytes, len, plistEndTag, strlen(plistEndTag));
    if (!endPtr) return nil;
    size_t endOffset = (size_t)(endPtr - bytes) + strlen(plistEndTag);

    const uint8_t *startPtr = MIFindBytes(bytes, endOffset, "<?xml", 5);
    if (!startPtr) {
        startPtr = MIFindBytes(bytes, endOffset, "<plist", 6);
    }
    if (!startPtr || (size_t)(startPtr - bytes) >= endOffset) return nil;

    size_t xmlLen = endOffset - (size_t)(startPtr - bytes);
    NSData *plistData = [NSData dataWithBytes:startPtr length:(NSUInteger)xmlLen];
    id obj = [NSPropertyListSerialization propertyListWithData:plistData
                                                       options:NSPropertyListImmutable
                                                        format:NULL
                                                         error:nil];
    return [obj isKindOfClass:[NSDictionary class]] ? (NSDictionary *)obj : nil;
}

+ (NSDictionary *)readSelfSecTaskEntitlements {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
#ifdef __APPLE__
    void *sec = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY);
    if (!sec) return [out copy];

    typedef void *MISecTaskRef;
    typedef MISecTaskRef (*MICreateSelfFn)(CFAllocatorRef);
    typedef CFTypeRef (*MICopyEntitlementFn)(MISecTaskRef, CFStringRef, CFErrorRef *);

    MICreateSelfFn fnCreate = (MICreateSelfFn)dlsym(sec, "SecTaskCreateFromSelf");
    MICopyEntitlementFn fnCopy = (MICopyEntitlementFn)dlsym(sec, "SecTaskCopyValueForEntitlement");
    if (!fnCreate || !fnCopy) return [out copy];

    MISecTaskRef task = fnCreate(NULL);
    if (!task) return [out copy];

    NSArray<NSString *> *keys = @[
        @"get-task-allow",
        @"application-identifier",
        @"com.apple.developer.team-identifier"
    ];
    for (NSString *k in keys) {
        CFErrorRef cerr = NULL;
        CFTypeRef val = fnCopy(task, (__bridge CFStringRef)k, &cerr);
        if (cerr) CFRelease(cerr);
        if (val) {
            id objcVal = (__bridge id)val;
            if (objcVal) [out setObject:objcVal forKey:k];
            CFRelease(val);
        }
    }
    CFRelease(task);
#endif
    return [out copy];
}

+ (MISigningInfo *)classifyWithProfileDictionary:(NSDictionary *)profile
                                    entitlements:(NSDictionary *)entitlements {
    MISigningInfo *info = [[MISigningInfo alloc] init];
    info.hasEmbeddedProfile = (profile != nil);

    NSDictionary *profileEnts = nil;
    if (profile) {
        id pe = [profile objectForKey:@"Entitlements"];
        if ([pe isKindOfClass:[NSDictionary class]]) {
            profileEnts = (NSDictionary *)pe;
        }
        id devList = [profile objectForKey:@"ProvisionedDevices"];
        if ([devList isKindOfClass:[NSArray class]]) {
            info.hasProvisionedDevices = YES;
        }
        id allDevs = [profile objectForKey:@"ProvisionsAllDevices"];
        if ([allDevs isKindOfClass:[NSNumber class]] && [(NSNumber *)allDevs boolValue]) {
            info.provisionsAllDevices = YES;
        }
        id exp = [profile objectForKey:@"ExpirationDate"];
        if ([exp isKindOfClass:[NSDate class]]) {
            info.expirationDate = (NSDate *)exp;
        }
        id pName = [profile objectForKey:@"Name"];
        if ([pName isKindOfClass:[NSString class]]) {
            info.profileName = (NSString *)pName;
        }
    }

    // Live SecTask entitlements take precedence for get-task-allow; fallback to profile Entitlements if omitted.
    id liveGTA = entitlements ? [entitlements objectForKey:@"get-task-allow"] : nil;
    id profGTA = profileEnts ? [profileEnts objectForKey:@"get-task-allow"] : nil;
    if (liveGTA != nil) {
        info.hasGetTaskAllowKey = YES;
        info.getTaskAllowValue = [liveGTA boolValue];
    } else if (profGTA != nil) {
        info.hasGetTaskAllowKey = YES;
        info.getTaskAllowValue = [profGTA boolValue];
    }

    id appID = entitlements ? [entitlements objectForKey:@"application-identifier"] : nil;
    if (![appID isKindOfClass:[NSString class]]) {
        appID = profileEnts ? [profileEnts objectForKey:@"application-identifier"] : nil;
    }
    if ([appID isKindOfClass:[NSString class]]) {
        info.applicationIdentifier = (NSString *)appID;
    }

    id teamID = entitlements ? [entitlements objectForKey:@"com.apple.developer.team-identifier"] : nil;
    if (![teamID isKindOfClass:[NSString class]]) {
        id teamArr = profile ? [profile objectForKey:@"TeamIdentifier"] : nil;
        if ([teamArr isKindOfClass:[NSArray class]]) {
            id first = [(NSArray *)teamArr firstObject];
            if ([first isKindOfClass:[NSString class]]) teamID = first;
        }
    }
    if ([teamID isKindOfClass:[NSString class]]) {
        info.teamIdentifier = (NSString *)teamID;
    }

    // Classification priority:
    // 1. Live SecTask (or profile fallback) get-task-allow = YES -> Development (開発署名)
    // 2. Embedded profile ProvisionsAllDevices = YES -> Enterprise/Distribution (配布署名)
    // 3. Embedded profile ProvisionedDevices present without get-task-allow = YES -> Ad Hoc Distribution (配布署名)
    // 4. Absent profile or unrecognized -> Other (その他)
    if (info.hasGetTaskAllowKey && info.getTaskAllowValue) {
        info.signingType = MISigningTypeDevelopment;
        info.signingLabel = @"開発署名";
        info.detailSummary = info.hasProvisionedDevices
            ? @"Development (ProvisionedDevices + get-task-allow=true)"
            : @"Development (get-task-allow=true)";
    } else if (!info.hasEmbeddedProfile) {
        info.signingType = MISigningTypeOther;
        info.signingLabel = @"その他";
        info.detailSummary = @"Other (no embedded.mobileprovision, get-task-allow!=true)";
    } else if (info.provisionsAllDevices) {
        info.signingType = MISigningTypeDistribution;
        info.signingLabel = @"配布署名";
        info.detailSummary = @"Distribution/Enterprise (ProvisionsAllDevices=true)";
    } else if (info.hasProvisionedDevices) {
        info.signingType = MISigningTypeDistribution;
        info.signingLabel = @"配布署名";
        info.detailSummary = @"Distribution/AdHoc (ProvisionedDevices without get-task-allow=true)";
    } else {
        info.signingType = MISigningTypeOther;
        info.signingLabel = @"その他";
        info.detailSummary = @"Other (unclassified profile without ProvisionedDevices/ProvisionsAllDevices/get-task-allow)";
    }

    return info;
}

+ (MISigningInfo *)detectCurrentAppSigningWithLogger:(MILogger *)logger {
    NSDictionary *profile = nil;
#ifdef __APPLE__
    NSString *bundlePath = [[NSBundle mainBundle] bundlePath];
    NSString *mpPath = bundlePath.length ? [bundlePath stringByAppendingPathComponent:@"embedded.mobileprovision"] : nil;
    if (mpPath.length && [[NSFileManager defaultManager] fileExistsAtPath:mpPath]) {
        NSData *raw = [NSData dataWithContentsOfFile:mpPath options:0 error:nil];
        profile = [self parseMobileProvisionData:raw];
    }
#endif

    NSDictionary *ents = [self readSelfSecTaskEntitlements];
    MISigningInfo *info = [self classifyWithProfileDictionary:profile entitlements:ents];

    if (logger) {
        [logger log:@"[Signing] type=%@ (%@) profilePresent=%@ profileName=%@ appID=%@ team=%@ getTaskAllow=%@ expEpoch=%lld",
         info.signingLabel,
         info.detailSummary,
         info.hasEmbeddedProfile ? @"YES" : @"NO",
         info.profileName ?: @"none",
         info.applicationIdentifier ?: @"none",
         info.teamIdentifier ?: @"none",
         info.hasGetTaskAllowKey ? (info.getTaskAllowValue ? @"true" : @"false") : @"absent",
         info.expirationDate ? (long long)[info.expirationDate timeIntervalSince1970] : 0LL];
    }
    return info;
}

@end
