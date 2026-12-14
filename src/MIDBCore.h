/*
 * MusicImporter - Runtime-adaptive MediaLibrary SQLite DB core (Foundation + sqlite3 only)
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import <Foundation/Foundation.h>
#import "MITypes.h"
#import "MILogger.h"

NS_ASSUME_NONNULL_BEGIN

typedef BOOL (^MIDBPathGrantBlock)(NSString *path, NSError * _Nullable * _Nullable error);

@interface MIDBCore : NSObject

/// Read-only schema + table/column/row-count + sample-row dump to outputFilePath.
/// If tempCopyDir is non-nil, copies the DB (+ -wal/-shm if present) inside tempCopyDir
/// first so zero files outside the app container are touched or mmap'd.
+ (BOOL)dumpSchemaFromDatabaseAtPath:(NSString *)dbPath
                       tempCopyDir:(nullable NSString *)tempCopyDir
                    outputFilePath:(NSString *)outputFilePath
                            logger:(nullable MILogger *)logger
                             error:(NSError * _Nullable * _Nullable)error;

/// Runs PRAGMA integrity_check (read-only). Returns @"ok" or diagnostic text, or nil on open failure.
+ (nullable NSString *)integrityCheckDatabaseAtPath:(NSString *)dbPath
                                        tempCopyDir:(nullable NSString *)tempCopyDir
                                              error:(NSError * _Nullable * _Nullable)error;

/// Inspects the DB read-only to select a template track, logs template diagnostics
/// (never logging other tracks' titles), probes candidate file paths on disk under
/// mediaRoot (derived from dbPath if nil), and decides destination directory & fallback.
+ (nullable MITemplateResolution *)inspectTemplateForDatabaseAtPath:(NSString *)dbPath
                                                        tempCopyDir:(nullable NSString *)tempCopyDir
                                                          mediaRoot:(nullable NSString *)mediaRoot
                                                         grantBlock:(nullable MIDBPathGrantBlock)grantBlock
                                                             logger:(nullable MILogger *)logger
                                                              error:(NSError * _Nullable * _Nullable)error;

/// Computes the DB location value by replacing the template location's basename
/// with filename (preserving any directory prefix), or "F00/<filename>" on fallback.
+ (NSString *)deriveLocationFromTemplate:(nullable MITemplateResolution *)resolution
                                filename:(NSString *)filename;

/// Inserts one track into MediaLibrary.sqlitedb inside BEGIN IMMEDIATE ... COMMIT
/// by cloning and remapping the chosen template across real ML3 tables.
/// Pass forceFailBeforeCommit = NO in production (YES is for rollback unit testing).
+ (MIDBInsertResult *)insertTrackWithMetadata:(MITrackMetadata *)metadata
                                 databasePath:(NSString *)dbPath
                               targetLocation:(NSString *)targetLocation
                     preferredTemplateItemPID:(int64_t)preferredTemplateItemPID
                         usedFallbackLocation:(BOOL)usedFallbackLocation
                        forceFailBeforeCommit:(BOOL)forceFailBeforeCommit
                                       logger:(nullable MILogger *)logger;

/// Extended track registration supporting Media root and path grant callback for best-effort artwork registration.
+ (MIDBInsertResult *)insertTrackWithMetadata:(MITrackMetadata *)metadata
                                 databasePath:(NSString *)dbPath
                               targetLocation:(NSString *)targetLocation
                     preferredTemplateItemPID:(int64_t)preferredTemplateItemPID
                         usedFallbackLocation:(BOOL)usedFallbackLocation
                                    mediaRoot:(nullable NSString *)mediaRoot
                                   grantBlock:(nullable MIDBPathGrantBlock)grantBlock
                        forceFailBeforeCommit:(BOOL)forceFailBeforeCommit
                                       logger:(nullable MILogger *)logger;

/// Deletes an imported track (item + satellites + entity_revision + item artwork tokens)
/// inside BEGIN IMMEDIATE ... COMMIT and runs PRAGMA integrity_check.
+ (BOOL)deleteTrackWithItemPID:(int64_t)itemPID
                  databasePath:(NSString *)dbPath
         forceFailBeforeCommit:(BOOL)forceFailBeforeCommit
                        logger:(nullable MILogger *)logger
                         error:(NSError * _Nullable * _Nullable)error;

/// Inspects item/artwork existence for a list of history item_pids using strictly
/// SQLITE_OPEN_READONLY and SELECT queries only (never writes or creates backups).
/// If tempCopyDir is non-nil, copies an O_RDONLY snapshot inside tempCopyDir and cleans it up.
+ (nullable NSDictionary<NSNumber *, NSDictionary *> *)inspectHistoryItemPIDs:(NSArray<NSNumber *> *)itemPIDs
                                                              inDatabaseAtPath:(NSString *)dbPath
                                                                   tempCopyDir:(nullable NSString *)tempCopyDir
                                                                         error:(NSError * _Nullable * _Nullable)error;

/// Scans MediaLibrary.sqlitedb using strictly SQLITE_OPEN_READONLY and SELECT queries only
/// for MusicImporter-style tracks (in_my_library=1, <8 uppercase A-Z>.{mp3,m4a,aac}, unprotected).
+ (nullable NSArray<NSDictionary *> *)detectImportCandidateTracksInDatabaseAtPath:(NSString *)dbPath
                                                                      tempCopyDir:(nullable NSString *)tempCopyDir
                                                                        mediaRoot:(nullable NSString *)mediaRoot
                                                                            error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
