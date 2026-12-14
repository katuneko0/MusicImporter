/*
 * MusicImporter - Imported track history persistence (Foundation only)
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import <Foundation/Foundation.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

@interface MIHistoryEntry : NSObject {
    NSString *_title;
    NSString *_artist;
    NSString *_album;
    int64_t _itemPID;
    NSString *_storedLocation;
    NSString *_filePath;
    int64_t _importedAtEpoch;
}
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, copy, nullable) NSString *album;
@property (nonatomic, assign) int64_t itemPID;
@property (nonatomic, copy) NSString *storedLocation;
@property (nonatomic, copy, nullable) NSString *filePath;
@property (nonatomic, assign) int64_t importedAtEpoch;

- (NSDate *)importedDate;
@end

@interface MIHistoryManager : NSObject

+ (NSString *)defaultHistoryFilePath;

/// Returns entries ordered newest-first.
+ (NSArray<MIHistoryEntry *> *)loadEntriesFromPath:(NSString *)plistPath;

+ (BOOL)saveEntries:(NSArray<MIHistoryEntry *> *)entries
             toPath:(NSString *)plistPath
              error:(NSError * _Nullable * _Nullable)error;

+ (BOOL)appendEntry:(MIHistoryEntry *)entry
             toPath:(NSString *)plistPath
              error:(NSError * _Nullable * _Nullable)error;

/// Appends entries whose itemPID is not yet present in plistPath (single atomic plist write).
/// Never writes to MediaLibrary.sqlitedb. Skips duplicates within entries or already saved.
+ (BOOL)appendEntriesIfAbsent:(NSArray<MIHistoryEntry *> *)entries
                       toPath:(NSString *)plistPath
                outAddedCount:(nullable NSUInteger *)outAddedCount
                        error:(NSError * _Nullable * _Nullable)error;

+ (BOOL)removeEntryWithItemPID:(int64_t)itemPID
                      fromPath:(NSString *)plistPath
                         error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
