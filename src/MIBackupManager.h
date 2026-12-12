/*
 * MusicImporter - Backup, restore, and safe audio copy manager (Foundation only)
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import <Foundation/Foundation.h>
#import "MILogger.h"

NS_ASSUME_NONNULL_BEGIN

typedef BOOL (^MIMediaGrantBlock)(NSString *path, NSError * _Nullable * _Nullable error);

@interface MIBackupFileEntry : NSObject {
    NSString *_filename;
    NSString *_originalPath;
    unsigned long long _size;
}
@property (nonatomic, copy) NSString *filename;
@property (nonatomic, copy) NSString *originalPath;
@property (nonatomic, assign) unsigned long long size;
@end

@interface MIBackupInfo : NSObject {
    NSString *_directoryPath;
    NSString *_manifestPath;
    NSString *_timestamp;
    NSString *_appIdentifier;
    NSString *_appVersion;
    NSDate *_createdAt;
    NSArray<MIBackupFileEntry *> *_files;
}
@property (nonatomic, copy) NSString *directoryPath;
@property (nonatomic, copy) NSString *manifestPath;
@property (nonatomic, copy) NSString *timestamp;
@property (nonatomic, copy) NSString *appIdentifier;
@property (nonatomic, copy) NSString *appVersion;
@property (nonatomic, strong, nullable) NSDate *createdAt;
@property (nonatomic, strong) NSArray<MIBackupFileEntry *> *files;
@end

@interface MIBackupManager : NSObject

+ (nullable MIBackupInfo *)backupDatabaseAtPath:(NSString *)dbPath
                                    backupsRoot:(NSString *)backupsRoot
                                     appVersion:(NSString *)appVersion
                                   keepMaxCount:(NSUInteger)keepMaxCount
                                         logger:(nullable MILogger *)logger
                                          error:(NSError * _Nullable * _Nullable)error;

+ (nullable MIBackupInfo *)latestBackupInRoot:(NSString *)backupsRoot
                                       logger:(nullable MILogger *)logger
                                        error:(NSError * _Nullable * _Nullable)error;

+ (BOOL)restoreBackup:(MIBackupInfo *)backup
           grantBlock:(nullable MIMediaGrantBlock)grantBlock
               logger:(nullable MILogger *)logger
                error:(NSError * _Nullable * _Nullable)error;

+ (BOOL)copyMP3SafelyFromPath:(NSString *)sourcePath
                 intoMusicDir:(NSString *)musicDir
                   grantBlock:(nullable MIMediaGrantBlock)grantBlock
            outRelativeFolder:(NSString * _Nullable * _Nullable)outFolder
                  outFilename:(NSString * _Nullable * _Nullable)outFilename
                  outFullPath:(NSString * _Nullable * _Nullable)outFullPath
                       logger:(nullable MILogger *)logger
                        error:(NSError * _Nullable * _Nullable)error;

/// Copies sourcePath into an explicit target directory with a non-overwriting
/// random 8-char uppercase filename preserving source extension (fallback .mp3), fsync, and copied-size check.
+ (BOOL)copyMP3SafelyFromPath:(NSString *)sourcePath
           intoDestinationDir:(NSString *)destDir
              createIfMissing:(BOOL)createIfMissing
                   grantBlock:(nullable MIMediaGrantBlock)grantBlock
                  outFilename:(NSString * _Nullable * _Nullable)outFilename
                  outFullPath:(NSString * _Nullable * _Nullable)outFullPath
                       logger:(nullable MILogger *)logger
                        error:(NSError * _Nullable * _Nullable)error;

+ (BOOL)removeFailedImportMP3AtPath:(NSString *)mp3Path
                              logger:(nullable MILogger *)logger;

@end

NS_ASSUME_NONNULL_END
