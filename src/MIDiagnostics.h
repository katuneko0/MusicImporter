/*
 * MusicImporter - Read-only self-diagnostics model, DB check, candidate detector, & report formatter (Foundation only)
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import <Foundation/Foundation.h>
#import "MIHistoryManager.h"
#import "MISigningDetector.h"

NS_ASSUME_NONNULL_BEGIN

@interface MIDiagnosticTrackItem : NSObject {
    NSString *_title;
    NSString *_artist;
    NSString *_album;
    int64_t _itemPID;
    int64_t _importedAtEpoch;
    BOOL _dbChecked;
    BOOL _dbRowExists;
    BOOL _itemExtraExists;
    BOOL _hasArtwork;
    BOOL _hasArtworkFileRow;
    BOOL _artworkTablePresent;
    BOOL _hasAlbumArtwork;
}
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, copy, nullable) NSString *album;
@property (nonatomic, assign) int64_t itemPID;
@property (nonatomic, assign) int64_t importedAtEpoch;
@property (nonatomic, assign) BOOL dbChecked;
@property (nonatomic, assign) BOOL dbRowExists;
@property (nonatomic, assign) BOOL itemExtraExists;
@property (nonatomic, assign) BOOL hasArtwork;
@property (nonatomic, assign) BOOL hasArtworkFileRow;
@property (nonatomic, assign) BOOL artworkTablePresent;
@property (nonatomic, assign) BOOL hasAlbumArtwork;

- (NSString *)dbRowStatusText;
- (NSString *)artworkStatusText;
- (NSString *)statusSummaryLine;
@end

@interface MIDetectedCandidateItem : NSObject {
    int64_t _itemPID;
    NSString *_title;
    NSString *_artist;
    NSString *_album;
    NSString *_storedLocation;
    NSString *_resolvedFilePath;
    BOOL _hasArtwork;
    BOOL _hasArtworkFileRow;
    BOOL _artworkTablePresent;
    BOOL _hasAlbumArtwork;
    int64_t _importedAtEpoch;
    BOOL _alreadyInHistory;
}
@property (nonatomic, assign) int64_t itemPID;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, copy, nullable) NSString *album;
@property (nonatomic, copy) NSString *storedLocation;
@property (nonatomic, copy, nullable) NSString *resolvedFilePath;
@property (nonatomic, assign) BOOL hasArtwork;
@property (nonatomic, assign) BOOL hasArtworkFileRow;
@property (nonatomic, assign) BOOL artworkTablePresent;
@property (nonatomic, assign) BOOL hasAlbumArtwork;
@property (nonatomic, assign) int64_t importedAtEpoch;
@property (nonatomic, assign) BOOL alreadyInHistory;

- (NSString *)artworkStatusText;
- (NSString *)candidateDetailSummary;
- (MIHistoryEntry *)historyEntryWithFallbackEpoch:(int64_t)fallbackEpoch;
@end

@interface MIDiagnosticsReport : NSObject {
    NSString *_appVersion;
    int64_t _generatedAtEpoch;
    MISigningInfo *_signingInfo;
    NSString *_signingTypeKey;
    NSString *_signingDisplayLabel;
    NSString *_expirationDisplayText;
    BOOL _dbReachable;
    NSString *_dbPath;
    NSString *_dbErrorMessage;
    NSArray<MIDiagnosticTrackItem *> *_trackItems;
    NSArray<MIDetectedCandidateItem *> *_detectedCandidates;
}
@property (nonatomic, copy) NSString *appVersion;
@property (nonatomic, assign) int64_t generatedAtEpoch;
@property (nonatomic, strong) MISigningInfo *signingInfo;
@property (nonatomic, copy) NSString *signingTypeKey;
@property (nonatomic, copy) NSString *signingDisplayLabel;
@property (nonatomic, copy) NSString *expirationDisplayText;
@property (nonatomic, assign) BOOL dbReachable;
@property (nonatomic, copy, nullable) NSString *dbPath;
@property (nonatomic, copy, nullable) NSString *dbErrorMessage;
@property (nonatomic, strong) NSArray<MIDiagnosticTrackItem *> *trackItems;
@property (nonatomic, strong) NSArray<MIDetectedCandidateItem *> *detectedCandidates;

- (NSString *)generatedAtDisplayText;
- (NSString *)dbConnectionStatusText;
- (NSString *)formattedReportText;
@end

@interface MIDiagnostics : NSObject

+ (NSString *)formatEpochSeconds:(int64_t)epochSeconds;

+ (MIDiagnosticsReport *)inspectHistoryEntries:(NSArray<MIHistoryEntry *> *)entries
                                  databasePath:(nullable NSString *)dbPath
                                   tempCopyDir:(nullable NSString *)tempCopyDir
                         preflightErrorMessage:(nullable NSString *)preflightErrorMessage
                                    appVersion:(nullable NSString *)appVersion
                                   signingInfo:(nullable MISigningInfo *)signingInfo;

+ (MIDiagnosticsReport *)inspectHistoryEntries:(NSArray<MIHistoryEntry *> *)entries
                                  databasePath:(nullable NSString *)dbPath
                                   tempCopyDir:(nullable NSString *)tempCopyDir
                                     mediaRoot:(nullable NSString *)mediaRoot
                         preflightErrorMessage:(nullable NSString *)preflightErrorMessage
                                    appVersion:(nullable NSString *)appVersion
                                   signingInfo:(nullable MISigningInfo *)signingInfo;

/// Writes selected non-history candidates into plistPath ONLY (never writes DB).
+ (BOOL)restoreCandidates:(NSArray<MIDetectedCandidateItem *> *)candidates
          intoHistoryPath:(NSString *)plistPath
            outAddedCount:(nullable NSUInteger *)outAddedCount
                    error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
