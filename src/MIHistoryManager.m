/*
 * MusicImporter - Imported track history persistence (Foundation only)
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import "MIHistoryManager.h"
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static NSString *const kMIHistoryErrorDomain = @"com.katuneko.musicimporter.history";

static NSError *MIHistoryMakeError(NSInteger code, NSString *msg) {
    return [NSError errorWithDomain:kMIHistoryErrorDomain
                               code:code
                           userInfo:@{ NSLocalizedDescriptionKey: msg ?: @"Unknown error" }];
}

static BOOL MIWriteDataAtomicallyPOSIX(NSData *data, NSString *destPath, NSError **error) {
    if (!data || !destPath.length) {
        if (error) *error = MIHistoryMakeError(EINVAL, @"履歴保存先が無効です");
        return NO;
    }

    NSString *parent = [destPath stringByDeletingLastPathComponent];
    if (parent.length) {
        if (![[NSFileManager defaultManager] createDirectoryAtPath:parent
                                       withIntermediateDirectories:YES
                                                        attributes:nil
                                                             error:error]) {
            return NO;
        }
    }

    NSString *tmpPath = [destPath stringByAppendingString:@".tmp"];
    int fd = open(tmpPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) {
        int e = errno;
        if (error) *error = MIHistoryMakeError(e, [NSString stringWithFormat:@"履歴一時ファイル作成失敗: %s", strerror(e)]);
        return NO;
    }

    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger remaining = data.length;
    NSUInteger offset = 0;
    while (remaining > 0) {
        ssize_t w = write(fd, bytes + offset, remaining);
        if (w <= 0) {
            if (w < 0 && errno == EINTR) continue;
            int e = (w < 0) ? errno : EIO;
            close(fd);
            unlink(tmpPath.fileSystemRepresentation);
            if (error) *error = MIHistoryMakeError(e, [NSString stringWithFormat:@"履歴書き込み失敗: %s", strerror(e)]);
            return NO;
        }
        offset += (NSUInteger)w;
        remaining -= (NSUInteger)w;
    }

    fsync(fd);
    close(fd);

    if (rename(tmpPath.fileSystemRepresentation, destPath.fileSystemRepresentation) != 0) {
        int e = errno;
        unlink(tmpPath.fileSystemRepresentation);
        if (error) *error = MIHistoryMakeError(e, [NSString stringWithFormat:@"履歴ファイル置換失敗: %s", strerror(e)]);
        return NO;
    }
    return YES;
}

@implementation MIHistoryEntry
@synthesize title = _title;
@synthesize artist = _artist;
@synthesize album = _album;
@synthesize itemPID = _itemPID;
@synthesize storedLocation = _storedLocation;
@synthesize filePath = _filePath;
@synthesize importedAtEpoch = _importedAtEpoch;

- (NSDate *)importedDate {
    return [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)self.importedAtEpoch];
}
@end

static NSString *MIHistoryString(NSDictionary *row, NSString *key) {
    id value = [row objectForKey:key];
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

@implementation MIHistoryManager

+ (NSString *)defaultHistoryFilePath {
    NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *docs = paths.firstObject ?: @"/tmp";
    return [docs stringByAppendingPathComponent:@"import-history.plist"];
}

+ (NSArray<MIHistoryEntry *> *)loadEntriesFromPath:(NSString *)plistPath {
    if (!plistPath.length || ![[NSFileManager defaultManager] fileExistsAtPath:plistPath]) {
        return @[];
    }
    NSData *data = [NSData dataWithContentsOfFile:plistPath options:0 error:nil];
    if (!data.length) return @[];

    id obj = [NSPropertyListSerialization propertyListWithData:data
                                                       options:NSPropertyListImmutable
                                                        format:NULL
                                                         error:nil];
    if (![obj isKindOfClass:[NSArray class]]) return @[];

    NSMutableArray<MIHistoryEntry *> *out = [NSMutableArray array];
    for (id raw in (NSArray *)obj) {
        if (![raw isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *d = (NSDictionary *)raw;
        id pidValue = [d objectForKey:@"itemPID"];
        if (![pidValue isKindOfClass:[NSNumber class]] && ![pidValue isKindOfClass:[NSString class]]) continue;
        int64_t pid = [pidValue longLongValue];
        if (pid == 0) continue;
        MIHistoryEntry *e = [[MIHistoryEntry alloc] init];
        e.title = MIHistoryString(d, @"title") ?: @"Untitled";
        e.artist = MIHistoryString(d, @"artist") ?: @"不明なアーティスト";
        e.album = MIHistoryString(d, @"album") ?: @"";
        e.itemPID = pid;
        e.storedLocation = MIHistoryString(d, @"storedLocation") ?: @"";
        e.filePath = MIHistoryString(d, @"filePath") ?: @"";
        id tsVal = [d objectForKey:@"importedAtEpoch"];
        e.importedAtEpoch = [tsVal isKindOfClass:[NSNumber class]] || [tsVal isKindOfClass:[NSString class]]
            ? [tsVal longLongValue] : 0;
        [out addObject:e];
    }
    return [out copy];
}

+ (BOOL)saveEntries:(NSArray<MIHistoryEntry *> *)entries
             toPath:(NSString *)plistPath
              error:(NSError **)error {
    NSMutableArray<NSDictionary *> *rawList = [NSMutableArray array];
    for (MIHistoryEntry *e in entries) {
        [rawList addObject:@{
            @"title": e.title ?: @"Untitled",
            @"artist": e.artist ?: @"不明なアーティスト",
            @"album": e.album ?: @"",
            @"itemPID": @(e.itemPID),
            @"storedLocation": e.storedLocation ?: @"",
            @"filePath": e.filePath ?: @"",
            @"importedAtEpoch": @(e.importedAtEpoch)
        }];
    }
    NSData *plistData = [NSPropertyListSerialization dataWithPropertyList:rawList
                                                                   format:NSPropertyListXMLFormat_v1_0
                                                                  options:0
                                                                    error:error];
    if (!plistData) {
        return NO;
    }
    return MIWriteDataAtomicallyPOSIX(plistData, plistPath, error);
}

+ (BOOL)appendEntry:(MIHistoryEntry *)entry
             toPath:(NSString *)plistPath
              error:(NSError **)error {
    if (!entry || entry.itemPID == 0) {
        if (error) *error = MIHistoryMakeError(EINVAL, @"履歴エントリが無効です");
        return NO;
    }
    if (entry.importedAtEpoch <= 0) {
        entry.importedAtEpoch = (int64_t)llround([[NSDate date] timeIntervalSince1970]);
    }
    NSArray<MIHistoryEntry *> *existing = [self loadEntriesFromPath:plistPath];
    NSMutableArray<MIHistoryEntry *> *updated = [NSMutableArray arrayWithObject:entry];
    for (MIHistoryEntry *e in existing) {
        if (e.itemPID != entry.itemPID) {
            [updated addObject:e];
        }
    }
    return [self saveEntries:updated toPath:plistPath error:error];
}

+ (BOOL)appendEntriesIfAbsent:(NSArray<MIHistoryEntry *> *)entries
                       toPath:(NSString *)plistPath
                outAddedCount:(NSUInteger *)outAddedCount
                        error:(NSError **)error {
    if (outAddedCount) *outAddedCount = 0;
    if (!entries.count) {
        return YES;
    }

    NSArray<MIHistoryEntry *> *existing = [self loadEntriesFromPath:plistPath];
    NSMutableSet<NSNumber *> *seenPIDs = [NSMutableSet set];
    for (MIHistoryEntry *e in existing) {
        [seenPIDs addObject:[NSNumber numberWithLongLong:e.itemPID]];
    }

    int64_t nowEpoch = (int64_t)llround([[NSDate date] timeIntervalSince1970]);
    NSMutableArray<MIHistoryEntry *> *toPrepend = [NSMutableArray array];
    for (MIHistoryEntry *cand in entries) {
        if (!cand || cand.itemPID == 0) continue;
        NSNumber *pidKey = [NSNumber numberWithLongLong:cand.itemPID];
        if ([seenPIDs containsObject:pidKey]) continue;
        [seenPIDs addObject:pidKey];
        if (cand.importedAtEpoch <= 0) {
            cand.importedAtEpoch = nowEpoch;
        }
        [toPrepend addObject:cand];
    }

    if (!toPrepend.count) {
        return YES;
    }

    NSMutableArray<MIHistoryEntry *> *updated = [NSMutableArray array];
    for (MIHistoryEntry *e in toPrepend) {
        [updated addObject:e];
    }
    for (MIHistoryEntry *e in existing) {
        [updated addObject:e];
    }
    if (![self saveEntries:updated toPath:plistPath error:error]) {
        return NO;
    }
    if (outAddedCount) *outAddedCount = toPrepend.count;
    return YES;
}

+ (BOOL)removeEntryWithItemPID:(int64_t)itemPID
                      fromPath:(NSString *)plistPath
                         error:(NSError **)error {
    NSArray<MIHistoryEntry *> *existing = [self loadEntriesFromPath:plistPath];
    NSMutableArray<MIHistoryEntry *> *filtered = [NSMutableArray array];
    for (MIHistoryEntry *e in existing) {
        if (e.itemPID != itemPID) {
            [filtered addObject:e];
        }
    }
    return [self saveEntries:filtered toPath:plistPath error:error];
}

@end
