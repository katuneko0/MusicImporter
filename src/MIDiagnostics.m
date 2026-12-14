/*
 * MusicImporter - Read-only self-diagnostics model, DB check, candidate detector, & report formatter (Foundation only)
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import "MIDiagnostics.h"
#import "MIDBCore.h"
#include <math.h>
#include <time.h>

static NSString *MIFormatArtworkStatusText(BOOL hasArtwork,
                                           BOOL hasArtworkFileRow,
                                           BOOL artworkTablePresent,
                                           BOOL hasAlbumArtwork) {
    if (hasArtwork) {
        if (artworkTablePresent && !hasArtworkFileRow) {
            return @"あり（artwork行なし）";
        }
        return @"あり";
    }
    if (hasAlbumArtwork) {
        return @"なし（アルバム側のみ）";
    }
    return @"なし";
}

@implementation MIDiagnosticTrackItem
@synthesize title = _title;
@synthesize artist = _artist;
@synthesize album = _album;
@synthesize itemPID = _itemPID;
@synthesize importedAtEpoch = _importedAtEpoch;
@synthesize dbChecked = _dbChecked;
@synthesize dbRowExists = _dbRowExists;
@synthesize itemExtraExists = _itemExtraExists;
@synthesize hasArtwork = _hasArtwork;
@synthesize hasArtworkFileRow = _hasArtworkFileRow;
@synthesize artworkTablePresent = _artworkTablePresent;
@synthesize hasAlbumArtwork = _hasAlbumArtwork;

- (NSString *)dbRowStatusText {
    if (!self.dbChecked) return @"不明（DB未接続）";
    return self.dbRowExists ? @"あり" : @"なし";
}

- (NSString *)artworkStatusText {
    if (!self.dbChecked) return @"不明（DB未接続）";
    if (!self.dbRowExists) return @"なし（DB行なし）";
    return MIFormatArtworkStatusText(self.hasArtwork,
                                     self.hasArtworkFileRow,
                                     self.artworkTablePresent,
                                     self.hasAlbumArtwork);
}

- (NSString *)statusSummaryLine {
    return [NSString stringWithFormat:@"DB行: %@  |  アートワーク: %@",
            [self dbRowStatusText],
            [self artworkStatusText]];
}

@end

@implementation MIDetectedCandidateItem
@synthesize itemPID = _itemPID;
@synthesize title = _title;
@synthesize artist = _artist;
@synthesize album = _album;
@synthesize storedLocation = _storedLocation;
@synthesize resolvedFilePath = _resolvedFilePath;
@synthesize hasArtwork = _hasArtwork;
@synthesize hasArtworkFileRow = _hasArtworkFileRow;
@synthesize artworkTablePresent = _artworkTablePresent;
@synthesize hasAlbumArtwork = _hasAlbumArtwork;
@synthesize importedAtEpoch = _importedAtEpoch;
@synthesize alreadyInHistory = _alreadyInHistory;

- (NSString *)artworkStatusText {
    return MIFormatArtworkStatusText(self.hasArtwork,
                                     self.hasArtworkFileRow,
                                     self.artworkTablePresent,
                                     self.hasAlbumArtwork);
}

- (NSString *)candidateDetailSummary {
    NSString *artist = self.artist.length ? self.artist : @"不明なアーティスト";
    NSString *album = self.album.length ? self.album : @"不明なアルバム";
    NSString *loc = self.storedLocation.length ? self.storedLocation : @"-";
    return [NSString stringWithFormat:@"アーティスト: %@  •  アルバム: %@\nアートワーク: %@  •  location: %@",
            artist, album, [self artworkStatusText], loc];
}

- (MIHistoryEntry *)historyEntryWithFallbackEpoch:(int64_t)fallbackEpoch {
    MIHistoryEntry *e = [[MIHistoryEntry alloc] init];
    e.title = self.title.length ? self.title : @"無題";
    e.artist = self.artist.length ? self.artist : @"不明なアーティスト";
    e.album = self.album.length ? self.album : @"";
    e.itemPID = self.itemPID;
    e.storedLocation = self.storedLocation ?: @"";
    e.filePath = self.resolvedFilePath;
    e.importedAtEpoch = (self.importedAtEpoch > 0) ? self.importedAtEpoch : fallbackEpoch;
    return e;
}

@end

@implementation MIDiagnosticsReport
@synthesize appVersion = _appVersion;
@synthesize generatedAtEpoch = _generatedAtEpoch;
@synthesize signingInfo = _signingInfo;
@synthesize signingTypeKey = _signingTypeKey;
@synthesize signingDisplayLabel = _signingDisplayLabel;
@synthesize expirationDisplayText = _expirationDisplayText;
@synthesize dbReachable = _dbReachable;
@synthesize dbPath = _dbPath;
@synthesize dbErrorMessage = _dbErrorMessage;
@synthesize trackItems = _trackItems;
@synthesize detectedCandidates = _detectedCandidates;

- (NSString *)generatedAtDisplayText {
    return [MIDiagnostics formatEpochSeconds:self.generatedAtEpoch];
}

- (NSString *)dbConnectionStatusText {
    if (self.dbReachable) {
        return @"接続成功（読み取り専用）";
    }
    return @"到達失敗";
}

- (NSString *)formattedReportText {
    NSMutableString *out = [NSMutableString string];
    NSString *ver = self.appVersion.length ? self.appVersion : @"1.0.1";
    [out appendFormat:@"MusicImporter %@ 自己診断レポート\n", ver];
    [out appendFormat:@"作成日時: %@\n\n", [self generatedAtDisplayText]];

    [out appendString:@"[署名情報]\n"];
    [out appendFormat:@"署名種別: %@\n", self.signingDisplayLabel ?: @"その他 (other)"];
    [out appendFormat:@"プロファイル有効期限: %@\n\n", self.expirationDisplayText ?: @"なし"];

    [out appendString:@"[ライブラリDB接続]\n"];
    [out appendFormat:@"状態: %@\n", [self dbConnectionStatusText]];
    if (!self.dbReachable && self.dbErrorMessage.length) {
        [out appendFormat:@"エラー: %@\n", self.dbErrorMessage];
    }
    [out appendString:@"\n"];

    [out appendFormat:@"[取り込み済み曲の状態 (%lu件)]\n", (unsigned long)self.trackItems.count];
    if (self.trackItems.count == 0) {
        [out appendString:@"取り込み履歴はありません\n"];
    } else {
        for (NSUInteger i = 0; i < self.trackItems.count; i++) {
            MIDiagnosticTrackItem *item = [self.trackItems objectAtIndex:i];
            NSString *title = item.title.length ? item.title : @"無題";
            NSString *artist = item.artist.length ? item.artist : @"不明なアーティスト";
            [out appendFormat:@"%lu. %@ / %@\n", (unsigned long)(i + 1), title, artist];
            [out appendFormat:@"   %@\n", [item statusSummaryLine]];
        }
    }

    [out appendFormat:@"\n[DBから検出した取り込み候補 (%lu件)]\n", (unsigned long)self.detectedCandidates.count];
    if (!self.dbReachable) {
        [out appendString:@"DBに到達できないため検出できません\n"];
    } else if (self.detectedCandidates.count == 0) {
        [out appendString:@"検出された候補はありません\n"];
    } else {
        [out appendString:@"他の方法で同期した曲が含まれる場合があります。復元する曲を確認してください。\n"];
        for (NSUInteger i = 0; i < self.detectedCandidates.count; i++) {
            MIDetectedCandidateItem *c = [self.detectedCandidates objectAtIndex:i];
            NSString *title = c.title.length ? c.title : @"無題";
            NSString *artist = c.artist.length ? c.artist : @"不明なアーティスト";
            NSString *album = c.album.length ? c.album : @"不明なアルバム";
            NSString *histFlag = c.alreadyInHistory ? @"履歴済み" : @"未登録";
            [out appendFormat:@"%lu. %@ / %@ / %@ [%@]\n",
             (unsigned long)(i + 1), title, artist, album, histFlag];
            [out appendFormat:@"   アートワーク: %@  |  location: %@\n",
             [c artworkStatusText],
             c.storedLocation.length ? c.storedLocation : @"-"];
        }
    }

    return [out copy];
}

@end

@implementation MIDiagnostics

+ (NSString *)formatEpochSeconds:(int64_t)epochSeconds {
    if (epochSeconds <= 0) return @"なし";
#ifdef __APPLE__
    NSDate *date = [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)epochSeconds];
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy/MM/dd HH:mm";
    return [df stringFromDate:date] ?: @"なし";
#else
    time_t t = (time_t)epochSeconds;
    struct tm tmLocal;
    if (!localtime_r(&t, &tmLocal)) return @"なし";
    char buf[32];
    if (strftime(buf, sizeof(buf), "%Y/%m/%d %H:%M", &tmLocal) == 0) return @"なし";
    return [NSString stringWithUTF8String:buf];
#endif
}

+ (NSString *)signingKeyForType:(MISigningType)signingType {
    switch (signingType) {
        case MISigningTypeDevelopment: return @"development";
        case MISigningTypeDistribution: return @"distribution";
        default: return @"other";
    }
}

+ (NSString *)signingLabelForType:(MISigningType)signingType {
    switch (signingType) {
        case MISigningTypeDevelopment: return @"開発署名 (development)";
        case MISigningTypeDistribution: return @"配布署名 (distribution)";
        default: return @"その他 (other)";
    }
}

+ (MIDiagnosticsReport *)inspectHistoryEntries:(NSArray<MIHistoryEntry *> *)entries
                                  databasePath:(nullable NSString *)dbPath
                                   tempCopyDir:(nullable NSString *)tempCopyDir
                         preflightErrorMessage:(nullable NSString *)preflightErrorMessage
                                    appVersion:(nullable NSString *)appVersion
                                   signingInfo:(nullable MISigningInfo *)signingInfo {
    return [self inspectHistoryEntries:entries
                          databasePath:dbPath
                           tempCopyDir:tempCopyDir
                             mediaRoot:nil
                 preflightErrorMessage:preflightErrorMessage
                            appVersion:appVersion
                           signingInfo:signingInfo];
}

+ (MIDiagnosticsReport *)inspectHistoryEntries:(NSArray<MIHistoryEntry *> *)entries
                                  databasePath:(nullable NSString *)dbPath
                                   tempCopyDir:(nullable NSString *)tempCopyDir
                                     mediaRoot:(nullable NSString *)mediaRoot
                         preflightErrorMessage:(nullable NSString *)preflightErrorMessage
                                    appVersion:(nullable NSString *)appVersion
                                   signingInfo:(nullable MISigningInfo *)signingInfo {
    MISigningInfo *resolvedSigning = signingInfo ?: [MISigningDetector detectCurrentAppSigningWithLogger:nil];

    MIDiagnosticsReport *report = [[MIDiagnosticsReport alloc] init];
    report.appVersion = appVersion.length ? appVersion : @"1.0.1";
    report.generatedAtEpoch = (int64_t)[[NSDate date] timeIntervalSince1970];
    report.signingInfo = resolvedSigning;
    report.signingTypeKey = [self signingKeyForType:resolvedSigning.signingType];
    report.signingDisplayLabel = [self signingLabelForType:resolvedSigning.signingType];
    if (resolvedSigning.expirationDate) {
        int64_t expEpoch = (int64_t)[resolvedSigning.expirationDate timeIntervalSince1970];
        report.expirationDisplayText = [self formatEpochSeconds:expEpoch];
    } else {
        report.expirationDisplayText = @"なし";
    }
    report.dbPath = dbPath;

    NSMutableSet<NSNumber *> *historyPIDs = [NSMutableSet set];
    NSMutableArray<NSNumber *> *pids = [NSMutableArray array];
    for (MIHistoryEntry *e in entries) {
        NSNumber *pidNum = [NSNumber numberWithLongLong:e.itemPID];
        [historyPIDs addObject:pidNum];
        [pids addObject:pidNum];
    }

    NSDictionary<NSNumber *, NSDictionary *> *dbMap = nil;
    NSArray<NSDictionary *> *rawCandidates = nil;

    if (preflightErrorMessage.length > 0) {
        report.dbReachable = NO;
        report.dbErrorMessage = preflightErrorMessage;
    } else if (!dbPath.length) {
        report.dbReachable = NO;
        report.dbErrorMessage = @"ミュージックライブラリ (MediaLibrary.sqlitedb) に到達できませんでした。";
    } else {
        NSError *dbErr = nil;
        dbMap = [MIDBCore inspectHistoryItemPIDs:pids
                                inDatabaseAtPath:dbPath
                                     tempCopyDir:tempCopyDir
                                           error:&dbErr];
        if (dbMap != nil) {
            report.dbReachable = YES;
            report.dbErrorMessage = nil;
            rawCandidates = [MIDBCore detectImportCandidateTracksInDatabaseAtPath:dbPath
                                                                     tempCopyDir:tempCopyDir
                                                                       mediaRoot:mediaRoot
                                                                           error:nil];
        } else {
            report.dbReachable = NO;
            report.dbErrorMessage = dbErr.localizedDescription.length
                ? dbErr.localizedDescription
                : @"ライブラリデータベースの読み取りに失敗しました。";
        }
    }

    NSMutableArray<MIDiagnosticTrackItem *> *items = [NSMutableArray array];
    for (MIHistoryEntry *e in entries) {
        MIDiagnosticTrackItem *item = [[MIDiagnosticTrackItem alloc] init];
        item.title = e.title.length ? e.title : @"無題";
        item.artist = e.artist.length ? e.artist : @"不明なアーティスト";
        item.album = e.album;
        item.itemPID = e.itemPID;
        item.importedAtEpoch = e.importedAtEpoch;

        if (dbMap != nil) {
            NSDictionary *row = [dbMap objectForKey:[NSNumber numberWithLongLong:e.itemPID]];
            item.dbChecked = YES;
            item.dbRowExists = [[row objectForKey:@"dbRowExists"] boolValue];
            item.itemExtraExists = [[row objectForKey:@"itemExtraExists"] boolValue];
            item.hasArtwork = [[row objectForKey:@"hasArtwork"] boolValue];
            item.hasArtworkFileRow = [[row objectForKey:@"hasArtworkFileRow"] boolValue];
            item.artworkTablePresent = [[row objectForKey:@"artworkTablePresent"] boolValue];
            item.hasAlbumArtwork = [[row objectForKey:@"hasAlbumArtwork"] boolValue];
        } else {
            item.dbChecked = NO;
            item.dbRowExists = NO;
            item.hasArtwork = NO;
        }
        [items addObject:item];
    }
    report.trackItems = [items copy];

    NSMutableArray<MIDetectedCandidateItem *> *cands = [NSMutableArray array];
    for (NSDictionary *d in (rawCandidates ?: @[])) {
        MIDetectedCandidateItem *c = [[MIDetectedCandidateItem alloc] init];
        c.itemPID = [[d objectForKey:@"itemPID"] longLongValue];
        c.title = [d objectForKey:@"title"] ?: @"無題";
        c.artist = [d objectForKey:@"artist"] ?: @"不明なアーティスト";
        NSString *alb = [d objectForKey:@"album"];
        c.album = alb.length ? alb : nil;
        c.storedLocation = [d objectForKey:@"storedLocation"] ?: @"";
        c.resolvedFilePath = [d objectForKey:@"filePath"];
        c.hasArtwork = [[d objectForKey:@"hasArtwork"] boolValue];
        c.hasArtworkFileRow = [[d objectForKey:@"hasArtworkFileRow"] boolValue];
        c.artworkTablePresent = [[d objectForKey:@"artworkTablePresent"] boolValue];
        c.hasAlbumArtwork = [[d objectForKey:@"hasAlbumArtwork"] boolValue];
        c.importedAtEpoch = [[d objectForKey:@"importedAtEpoch"] longLongValue];
        c.alreadyInHistory = [historyPIDs containsObject:[NSNumber numberWithLongLong:c.itemPID]];
        [cands addObject:c];
    }
    report.detectedCandidates = [cands copy];

    return report;
}

+ (BOOL)restoreCandidates:(NSArray<MIDetectedCandidateItem *> *)candidates
          intoHistoryPath:(NSString *)plistPath
            outAddedCount:(NSUInteger *)outAddedCount
                    error:(NSError **)error {
    if (outAddedCount) *outAddedCount = 0;
    if (!candidates.count) return YES;

    int64_t nowEpoch = (int64_t)llround([[NSDate date] timeIntervalSince1970]);
    NSMutableArray<MIHistoryEntry *> *entries = [NSMutableArray array];
    for (MIDetectedCandidateItem *c in candidates) {
        if (!c || c.itemPID == 0 || c.alreadyInHistory) continue;
        [entries addObject:[c historyEntryWithFallbackEpoch:nowEpoch]];
    }
    return [MIHistoryManager appendEntriesIfAbsent:entries
                                            toPath:plistPath
                                     outAddedCount:outAddedCount
                                             error:error];
}

@end
