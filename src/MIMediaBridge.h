/*
 * MusicImporter - hotd0g Media access bridge & AVURLAsset metadata reader
 * Copyright (C) 2026 Katuneko
 *
 * Uses hotd0g by lostfnm / Simon Münch (GPL-3.0).
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "MITypes.h"
#if !MI_FILES_ONLY
#import "MILogger.h"
#import "MIBackupManager.h"
#import "MIHistoryManager.h"
#import "MIDiagnostics.h"
#import "MISigningDetector.h"
#endif

NS_ASSUME_NONNULL_BEGIN

#if !MI_FILES_ONLY
extern NSString *const kMIMediaRootPath;
extern NSString *const kMIiTunesControlPath;
extern NSString *const kMIExpectedDBPath;
#endif

@interface MIMediaBridge : NSObject

+ (NSString *)documentsDirectory;
+ (NSString *)stagingDirectory;

#if !MI_FILES_ONLY
+ (NSString *)backupsDirectory;
+ (void)configureShimLoggingWithLogger:(nullable MILogger *)logger;
+ (void)logIdentityAndAttributionWithLogger:(nullable MILogger *)logger;
#endif

/// Normalizes an arbitrary UIImage or encoded image bytes into JPEG (max 1200x1200, quality 0.85).
+ (nullable NSData *)normalizeArtworkFromImage:(nullable UIImage *)image;
+ (nullable NSData *)normalizeArtworkImageData:(nullable NSData *)rawData;

/// Reads ID3 / iTunes / common metadata, embedded artwork (normalized to JPEG),
/// and audio properties via AVURLAsset (.mp3, .m4a, .aac).
+ (void)readAudioMetadataAtURL:(NSURL *)fileURL
                    completion:(void (^)(MITrackMetadata * _Nullable metadata, NSString * _Nullable warning, NSError * _Nullable error))completion;

/// Backwards-compatible alias for readAudioMetadataAtURL:completion:.
+ (void)readMP3MetadataAtURL:(NSURL *)fileURL
                  completion:(void (^)(MITrackMetadata * _Nullable metadata, NSString * _Nullable warning, NSError * _Nullable error))completion;

#if !MI_FILES_ONLY
/// Sequentially imports one or more tracks using a single DB backup and shared template resolution.
/// Failure of an individual track never aborts subsequent tracks in the batch.
+ (NSDictionary *)executeBatchImportWithTracks:(NSArray<MITrackMetadata *> *)tracks
                                        logger:(nullable MILogger *)logger
                                      progress:(void (^ _Nullable)(NSUInteger currentIndex, NSUInteger totalCount, MITrackMetadata *track))progress;

/// Single-track convenience wrapper around executeBatchImportWithTracks:.
+ (NSDictionary *)executeImportWithMetadata:(MITrackMetadata *)metadata
                              sourceMP3Path:(NSString *)sourceMP3Path
                                     logger:(nullable MILogger *)logger;

/// Deletes an imported track from MediaLibrary.sqlitedb (backup-first), removes the copied file,
/// and removes its history entry. Keeps history entry if DB deletion fails.
+ (BOOL)deleteHistoryEntry:(MIHistoryEntry *)entry
                    logger:(nullable MILogger *)logger
          outSiriGuidance:(BOOL * _Nullable)outSiriGuidance
                    error:(NSError * _Nullable * _Nullable)error;

+ (nullable MIBackupInfo *)latestBackupWithLogger:(nullable MILogger *)logger error:(NSError * _Nullable * _Nullable)error;

+ (BOOL)restoreLatestBackupWithLogger:(nullable MILogger *)logger
                      outRestoredInfo:(MIBackupInfo * _Nullable * _Nullable)outInfo
                  outIntegritySummary:(NSString * _Nullable * _Nullable)outIntegrity
                                error:(NSError * _Nullable * _Nullable)error;

/// Runs read-only self-diagnostics across signing info and imported history tracks
/// using SQLITE_OPEN_READONLY and SELECT queries only (no writes or backups).
+ (MIDiagnosticsReport *)runReadOnlyDiagnosticsWithSigningInfo:(nullable MISigningInfo *)signingInfo;

/// Restores selected detected candidates into the in-app history plist ONLY (never modifies DB).
+ (BOOL)restoreDiagnosticCandidates:(NSArray<MIDetectedCandidateItem *> *)candidates
                      outAddedCount:(nullable NSUInteger *)outAddedCount
                              error:(NSError * _Nullable * _Nullable)error;

#endif
@end

NS_ASSUME_NONNULL_END
