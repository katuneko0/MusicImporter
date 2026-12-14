/*
 * MusicImporter - hotd0g Media access bridge & AVURLAsset metadata reader
 * Copyright (C) 2026 Katuneko
 *
 * Uses hotd0g by lostfnm / Simon Münch (GPL-3.0).
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import "MIMediaBridge.h"
#if !MI_FILES_ONLY
#import "Hotd0gShim.h"
#import "MIDBCore.h"
#endif
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#include <errno.h>
#include <math.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#if !MI_FILES_ONLY
NSString *const kMIMediaRootPath = @"/private/var/mobile/Media";
NSString *const kMIiTunesControlPath = @"/private/var/mobile/Media/iTunes_Control";
NSString *const kMIExpectedDBPath = @"/private/var/mobile/Media/iTunes_Control/iTunes/MediaLibrary.sqlitedb";

static NSString *const kMISiriGuidanceMessage =
    @"設定でSiriをオンにしてからもう一度お試しください。\n改善しない場合は、しばらく待ってから再度お試しください。";
#endif

static NSString *const kMIBridgeErrorDomain = @"com.katuneko.musicimporter.bridge";

static NSError *MIBridgeError(NSInteger code, NSString *msg) {
    return [NSError errorWithDomain:kMIBridgeErrorDomain
                               code:code
                           userInfo:@{ NSLocalizedDescriptionKey: msg ?: @"処理中にエラーが発生しました。" }];
}

@implementation MIMediaBridge

+ (NSString *)documentsDirectory {
    NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    return paths.firstObject ?: NSTemporaryDirectory();
}

+ (NSString *)stagingDirectory {
#if MI_FILES_ONLY
    return [NSTemporaryDirectory() stringByAppendingPathComponent:@"PendingAudio"];
#else
    return [[self documentsDirectory] stringByAppendingPathComponent:@"Staging"];
#endif
}

#if !MI_FILES_ONLY
+ (NSString *)backupsDirectory {
    return [[self documentsDirectory] stringByAppendingPathComponent:@"Backups"];
}

+ (void)configureShimLoggingWithLogger:(MILogger *)logger {
    hd_set_logger(^(NSString *line) {
        if (line.length) {
            [logger log:@"[hotd0g] %@", line];
        }
    });
}

+ (void)logIdentityAndAttributionWithLogger:(MILogger *)logger {
    [logger log:@"========================================"];
    [logger log:@"MusicImporter 1.0.1 (com.katuneko.musicimporter) by Katuneko"];
    [logger log:@"Attribution: hotd0g by lostfnm / Simon Münch (GPL-3.0)"];
    NSDictionary *ident = hd_identity();
    [logger log:@"Device: machine=%@ os=%@ build=%@ bundle=%@ uid=%@ pid=%@",
     ident[@"machine"] ?: @"?",
     ident[@"os"] ?: @"?",
     ident[@"build"] ?: @"?",
     ident[@"bundleID"] ?: @"?",
     ident[@"uid"] ?: @"?",
     ident[@"pid"] ?: @"?"];
    [logger log:@"Log file: %@", logger.logFilePath ?: @"(none)"];
    [logger log:@"Backups dir: %@", [self backupsDirectory]];
    [logger log:@"========================================"];
}

+ (BOOL)grantPathViaHotd0g:(NSString *)path logger:(MILogger *)logger outGrant:(NSDictionary **)outGrant error:(NSError **)error {
    NSDictionary *conn = hd_connect();
    [logger log:@"[hotd0g] hd_connect -> ok=%@ protocolReal=%@ classes=%@ control=%@ error=%@",
     conn[@"ok"] ?: @NO,
     conn[@"protocolReal"] ?: @NO,
     conn[@"classes"] ?: @0,
     conn[@"control"] ?: @"?",
     conn[@"error"] ?: @"none"];
    if (![conn[@"ok"] boolValue]) {
        if (error) *error = MIBridgeError(10, kMISiriGuidanceMessage);
        return NO;
    }

    NSDictionary *grant = hd_photos_grant(path);
    if (outGrant) *outGrant = grant;
    [logger log:@"[hotd0g] hd_photos_grant(%@) -> ok=%@ state=%@ token=%@ (%@B) attempts=[%@] url=%@ beforeErr=%@ afterErr=%@ err=%@",
     path,
     grant[@"ok"] ?: @NO,
     grant[@"state"] ?: @"?",
     grant[@"tokenClass"] ?: @"none",
     grant[@"tokenBytes"] ?: @0,
     grant[@"attempts"] ?: @"-",
     grant[@"url"] ?: @"?",
     grant[@"beforeOpenError"] ?: @"?",
     grant[@"afterOpenError"] ?: @"?",
     grant[@"error"] ?: @"none"];

    if (![grant[@"ok"] boolValue]) {
        if (error) *error = MIBridgeError(11, kMISiriGuidanceMessage);
        return NO;
    }
    return YES;
}

+ (void)searchSQLiteCandidatesUnder:(NSString *)dirPath
                              depth:(int)depth
                           maxDepth:(int)maxDepth
                         candidates:(NSMutableArray<NSString *> *)candidates
                             logger:(MILogger *)logger {
    if (depth > maxDepth) return;
    NSDictionary *list = hd_list(dirPath);
    if (![list[@"ok"] boolValue]) return;
    NSArray *entries = list[@"entries"];
    for (NSDictionary *e in entries) {
        NSString *name = e[@"name"];
        NSString *full = e[@"path"];
        BOOL isDir = [e[@"isDir"] boolValue] || [e[@"linkIsDir"] boolValue];
        if (!name.length || !full.length) continue;
        NSString *lower = name.lowercaseString;
        if (!isDir && ([lower containsString:@"medialibrary"] || [lower hasSuffix:@".sqlitedb"] || [lower hasSuffix:@".sqlite"])) {
            [candidates addObject:full];
            [logger log:@"[Search] 候補DB発見: %@ (size=%@ W_OK=%@)", full, e[@"size"] ?: @0, e[@"writable"] ?: @NO];
        } else if (isDir && ![e[@"isLink"] boolValue]) {
            [self searchSQLiteCandidatesUnder:full depth:(depth + 1) maxDepth:maxDepth candidates:candidates logger:logger];
        }
    }
}

+ (nullable NSString *)locateMediaLibraryDBWithLogger:(MILogger *)logger
                                         requireWrite:(BOOL)requireWrite
                                            outStatus:(NSDictionary **)outStatus
                                                error:(NSError **)error {
    NSDictionary *mediaList = hd_list(kMIMediaRootPath);
    [logger log:@"[Media] list %@ -> ok=%@ entries=%lu errno=%@",
     kMIMediaRootPath,
     mediaList[@"ok"] ?: @NO,
     (unsigned long)[mediaList[@"entries"] count],
     mediaList[@"errnoValue"] ?: @0];

    NSDictionary *ctrlList = hd_list(kMIiTunesControlPath);
    [logger log:@"[Media] list %@ -> ok=%@ entries=%lu errno=%@",
     kMIiTunesControlPath,
     ctrlList[@"ok"] ?: @NO,
     (unsigned long)[ctrlList[@"entries"] count],
     ctrlList[@"errnoValue"] ?: @0];

    if (![ctrlList[@"ok"] boolValue]) {
        [logger log:@"[Media] iTunes_Controlサブパスgrantを再試行します"];
        [self grantPathViaHotd0g:kMIiTunesControlPath logger:logger outGrant:nil error:nil];
    }

    NSString *dbPath = nil;
    NSDictionary *st = hd_status(kMIExpectedDBPath);
    if ([st[@"exists"] boolValue]) {
        dbPath = kMIExpectedDBPath;
        [logger log:@"[DB] 想定パスに存在: %@", dbPath];
    } else {
        [logger log:@"[DB] 想定パスに存在しないため探索: %@", kMIExpectedDBPath];
        NSMutableArray<NSString *> *cands = [NSMutableArray array];
        [self searchSQLiteCandidatesUnder:kMIiTunesControlPath depth:0 maxDepth:5 candidates:cands logger:logger];
        for (NSString *c in cands) {
            if ([c.lastPathComponent isEqualToString:@"MediaLibrary.sqlitedb"]) {
                dbPath = c;
                break;
            }
        }
        if (!dbPath) {
            if (error) *error = MIBridgeError(ENOENT, @"ミュージックライブラリが見つかりません。純正ミュージックアプリを一度起動してからお試しください。");
            return nil;
        }
    }

    st = hd_status(dbPath);
    if (requireWrite && ![st[@"writable"] boolValue]) {
        [logger log:@"[DB] 個別パスgrantを再試行"];
        [self grantPathViaHotd0g:[dbPath stringByDeletingLastPathComponent] logger:logger outGrant:nil error:nil];
        [self grantPathViaHotd0g:dbPath logger:logger outGrant:nil error:nil];
        st = hd_status(dbPath);
    }

    NSDictionary *walSt = hd_status([dbPath stringByAppendingString:@"-wal"]);
    NSDictionary *shmSt = hd_status([dbPath stringByAppendingString:@"-shm"]);
    [logger log:@"[DB] path=%@ size=%@ R_OK=%@ W_OK=%@ (walExists=%@ walSize=%@ shmExists=%@ shmSize=%@)",
     dbPath,
     st[@"size"] ?: @0,
     st[@"readable"] ?: @NO,
     st[@"writable"] ?: @NO,
     walSt[@"exists"] ?: @NO,
     walSt[@"size"] ?: @0,
     shmSt[@"exists"] ?: @NO,
     shmSt[@"size"] ?: @0];

    if (outStatus) *outStatus = st;
    if (![st[@"readable"] boolValue] || (requireWrite && ![st[@"writable"] boolValue])) {
        if (error) *error = MIBridgeError(EACCES, kMISiriGuidanceMessage);
        return nil;
    }
    return dbPath;
}

+ (NSString *)mediaRootFromDBPath:(NSString *)dbPath {
    NSString *iTunesDir = [dbPath stringByDeletingLastPathComponent];
    NSString *controlDir = [[iTunesDir lastPathComponent] isEqualToString:@"iTunes"]
        ? [iTunesDir stringByDeletingLastPathComponent]
        : iTunesDir;
    if ([[controlDir lastPathComponent] isEqualToString:@"iTunes_Control"]) {
        return [controlDir stringByDeletingLastPathComponent];
    }
    return kMIMediaRootPath;
}
#endif

+ (NSInteger)extractFourDigitYearFromMetadataItem:(AVMetadataItem *)item {
    NSString *value = [item.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (value.length && [value rangeOfString:@"^([0-9]{1,4}$|[0-9]{4}[-/ ])" options:NSRegularExpressionSearch].location == 0) {
        return value.integerValue;
    }
    if (value.length && [value rangeOfString:@"^[0-9]{1,2}[-/][0-9]{1,2}[-/][0-9]{4}$"
                                   options:NSRegularExpressionSearch].location == 0) {
        return [[value substringFromIndex:value.length - 4] integerValue];
    }
    NSInteger year = value.length ? 0 : item.numberValue.integerValue;
    if (item.dateValue) {
        NSCalendar *calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
        calendar.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
        year = [calendar component:NSCalendarUnitYear fromDate:item.dateValue];
    }
    return year >= 1 && year <= 9999 ? year : 0;
}

static void MIParseNumberAndTotalFromMetadataItem(AVMetadataItem *item, NSInteger *outNum, NSInteger *outTotal) {
    NSInteger num = 0;
    NSInteger total = 0;
    if (item.numberValue) {
        NSInteger n = item.numberValue.integerValue;
        if (n > 0) num = n;
    }
    NSString *sval = item.stringValue;
    if (sval.length) {
        NSArray<NSString *> *parts = [sval componentsSeparatedByString:@"/"];
        NSInteger n = parts.firstObject.integerValue;
        if (n > 0 && num == 0) num = n;
        if (parts.count >= 2) {
            NSInteger t = [parts[1] integerValue];
            if (t > 0) total = t;
        }
    }
    NSData *data = item.dataValue;
    if (data.length >= 4) {
        const uint8_t *b = (const uint8_t *)data.bytes;
        NSInteger n = ((NSInteger)b[2] << 8) | (NSInteger)b[3];
        if (n > 0 && n < 1000 && num == 0) num = n;
        if (data.length >= 6) {
            NSInteger t = ((NSInteger)b[4] << 8) | (NSInteger)b[5];
            if (t > 0 && t < 1000 && total == 0) total = t;
        }
    }
    if (outNum && num > 0) *outNum = num;
    if (outTotal && total > 0) *outTotal = total;
}

static NSData * _Nullable MIExtractRawImageDataFromMetadataItem(AVMetadataItem *item) {
    if (item.dataValue.length > 0) return item.dataValue;
    id val = item.value;
    if ([val isKindOfClass:[NSData class]]) return (NSData *)val;
    if ([val isKindOfClass:[NSDictionary class]]) {
        id dataVal = [(NSDictionary *)val objectForKey:@"data"];
        if ([dataVal isKindOfClass:[NSData class]]) return (NSData *)dataVal;
    }
    return nil;
}

+ (nullable NSData *)normalizeArtworkFromImage:(nullable UIImage *)image {
    if (!image || image.size.width <= 0.0 || image.size.height <= 0.0) return nil;
    CGFloat maxDim = 1200.0;
    CGFloat w = image.size.width * MAX(1.0, image.scale);
    CGFloat h = image.size.height * MAX(1.0, image.scale);
    // Avoid upscaling unnecessarily if UIImage scale=1 already; clamp pixel dimensions at 1200px
    if (w <= 0 || h <= 0) {
        w = image.size.width;
        h = image.size.height;
    }
    CGFloat scaleFactor = 1.0;
    if (MAX(w, h) > maxDim) {
        scaleFactor = maxDim / MAX(w, h);
    }
    CGSize targetSize = CGSizeMake(MAX(1.0, floor(w * scaleFactor + 0.5)), MAX(1.0, floor(h * scaleFactor + 0.5)));

    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.scale = 1.0;
    fmt.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:targetSize format:fmt];
    UIImage *rendered = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        (void)ctx;
        [[UIColor blackColor] setFill];
        UIRectFill(CGRectMake(0, 0, targetSize.width, targetSize.height));
        [image drawInRect:CGRectMake(0, 0, targetSize.width, targetSize.height)];
    }];
    return UIImageJPEGRepresentation(rendered, 0.85);
}

+ (nullable NSData *)normalizeArtworkImageData:(nullable NSData *)rawData {
    if (!rawData.length) return nil;
    UIImage *img = [UIImage imageWithData:rawData];
    if (!img) return nil;
    return [self normalizeArtworkFromImage:img];
}

+ (void)readMP3MetadataAtURL:(NSURL *)fileURL
                  completion:(void (^)(MITrackMetadata * _Nullable, NSString * _Nullable, NSError * _Nullable))completion {
    [self readAudioMetadataAtURL:fileURL completion:completion];
}

+ (void)readAudioMetadataAtURL:(NSURL *)fileURL
                    completion:(void (^)(MITrackMetadata * _Nullable, NSString * _Nullable, NSError * _Nullable))completion {
    if (!fileURL.isFileURL || !fileURL.path.length) {
        if (completion) completion(nil, nil, MIBridgeError(EINVAL, @"選択したファイルを読み込めませんでした。"));
        return;
    }

    NSString *ext = fileURL.pathExtension.lowercaseString;
    NSString *warning = nil;
    BOOL supportedExt = ([ext isEqualToString:@"mp3"] || [ext isEqualToString:@"m4a"] || [ext isEqualToString:@"aac"]);
    if (!supportedExt) {
        warning = @"未対応の形式のファイルです。.mp3 / .m4a / .aac をおすすめします。";
    }

    struct stat st;
    unsigned long long fileSize = 0;
    if (stat(fileURL.path.fileSystemRepresentation, &st) == 0) {
        fileSize = (unsigned long long)st.st_size;
    }

    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:fileURL options:nil];
    NSArray<NSString *> *keys = @[ @"commonMetadata", @"duration", @"metadata" ];
    [asset loadValuesAsynchronouslyForKeys:keys completionHandler:^{
        NSString *title = nil;
        NSString *artist = nil;
        NSString *album = nil;
        NSString *albumArtist = nil;
        NSString *genre = nil;
        NSString *composer = nil;
        NSInteger trackNum = 1;
        NSInteger trackTotal = 0;
        NSInteger discNum = 1;
        NSInteger discTotal = 0;
        NSInteger year = 0;
        double durationSec = 0.0;
        NSData *rawArtwork = nil;

        AVKeyValueStatus durStatus = [asset statusOfValueForKey:@"duration" error:nil];
        if (durStatus == AVKeyValueStatusLoaded) {
            CMTime d = asset.duration;
            if (CMTIME_IS_NUMERIC(d)) {
                double sec = CMTimeGetSeconds(d);
                if (isfinite(sec) && sec > 0.0) durationSec = sec;
            }
        }

        if ([asset statusOfValueForKey:@"commonMetadata" error:nil] == AVKeyValueStatusLoaded) {
            for (AVMetadataItem *item in asset.commonMetadata) {
                // ID3 items retain their original identifiers even in commonMetadata.
                AVMetadataKey key = item.commonKey;
                if ([key isEqualToString:AVMetadataCommonKeyTitle] && !title.length) {
                    title = item.stringValue;
                } else if ([key isEqualToString:AVMetadataCommonKeyArtist] && !artist.length) {
                    artist = item.stringValue;
                } else if ([key isEqualToString:AVMetadataCommonKeyAlbumName] && !album.length) {
                    album = item.stringValue;
                } else if ([key isEqualToString:AVMetadataCommonKeyType] && !genre.length) {
                    genre = item.stringValue;
                } else if ([key isEqualToString:AVMetadataCommonKeyCreationDate] && year == 0) {
                    year = [self extractFourDigitYearFromMetadataItem:item];
                } else if ([key isEqualToString:AVMetadataCommonKeyArtwork] && !rawArtwork.length) {
                    rawArtwork = MIExtractRawImageDataFromMetadataItem(item);
                }
            }
        }

        if ([asset statusOfValueForKey:@"metadata" error:nil] == AVKeyValueStatusLoaded) {
            for (AVMetadataItem *item in asset.metadata) {
                NSString *ident = item.identifier;
                NSString *sval = item.stringValue;
                if (([ident isEqualToString:AVMetadataIdentifieriTunesMetadataSongName] ||
                     [item.key isEqual:AVMetadataiTunesMetadataKeySongName]) &&
                    !title.length && sval.length) {
                    title = sval;
                } else if (([ident isEqualToString:AVMetadataIdentifieriTunesMetadataArtist] ||
                            [item.key isEqual:AVMetadataiTunesMetadataKeyArtist]) &&
                           !artist.length && sval.length) {
                    artist = sval;
                } else if (([ident isEqualToString:AVMetadataIdentifieriTunesMetadataAlbum] ||
                            [item.key isEqual:AVMetadataiTunesMetadataKeyAlbum]) &&
                           !album.length && sval.length) {
                    album = sval;
                } else if ([ident isEqualToString:AVMetadataIdentifierID3MetadataBand] ||
                           [ident isEqualToString:AVMetadataIdentifieriTunesMetadataAlbumArtist] ||
                           [item.key isEqual:AVMetadataiTunesMetadataKeyAlbumArtist]) {
                    if (!albumArtist.length && sval.length) albumArtist = sval;
                } else if ([ident isEqualToString:AVMetadataIdentifierID3MetadataContentType] ||
                           [ident isEqualToString:AVMetadataIdentifieriTunesMetadataUserGenre] ||
                           [ident isEqualToString:AVMetadataIdentifieriTunesMetadataPredefinedGenre] ||
                           [item.key isEqual:AVMetadataiTunesMetadataKeyUserGenre] ||
                           [item.key isEqual:AVMetadataiTunesMetadataKeyPredefinedGenre]) {
                    if (!genre.length && sval.length) genre = sval;
                } else if ([ident isEqualToString:AVMetadataIdentifierID3MetadataComposer] ||
                           [ident isEqualToString:AVMetadataIdentifieriTunesMetadataComposer] ||
                           [item.key isEqual:AVMetadataiTunesMetadataKeyComposer]) {
                    if (!composer.length && sval.length) composer = sval;
                } else if ([ident isEqualToString:AVMetadataIdentifierID3MetadataTrackNumber] ||
                           [ident isEqualToString:AVMetadataIdentifieriTunesMetadataTrackNumber] ||
                           [item.key isEqual:AVMetadataiTunesMetadataKeyTrackNumber]) {
                    MIParseNumberAndTotalFromMetadataItem(item, &trackNum, &trackTotal);
                } else if ([ident isEqualToString:AVMetadataIdentifierID3MetadataPartOfASet] ||
                           [ident isEqualToString:AVMetadataIdentifieriTunesMetadataDiscNumber] ||
                           [item.key isEqual:AVMetadataiTunesMetadataKeyDiscNumber]) {
                    MIParseNumberAndTotalFromMetadataItem(item, &discNum, &discTotal);
                } else if (year == 0 &&
                           ([ident isEqualToString:AVMetadataIdentifierID3MetadataYear] ||
                            [ident isEqualToString:AVMetadataIdentifierID3MetadataRecordingTime] ||
                            [ident isEqualToString:AVMetadataIdentifieriTunesMetadataReleaseDate] ||
                            [item.key isEqual:AVMetadataiTunesMetadataKeyReleaseDate])) {
                    year = [self extractFourDigitYearFromMetadataItem:item];
                } else if (!rawArtwork.length &&
                           ([ident isEqualToString:AVMetadataIdentifierID3MetadataAttachedPicture] ||
                            [ident isEqualToString:AVMetadataIdentifieriTunesMetadataCoverArt] ||
                            [item.key isEqual:AVMetadataiTunesMetadataKeyCoverArt])) {
                    rawArtwork = MIExtractRawImageDataFromMetadataItem(item);
                }
            }
        }

        if (!title.length) {
            title = [[fileURL.lastPathComponent stringByDeletingPathExtension] copy];
        }

        NSData *normalizedArt = [self normalizeArtworkImageData:rawArtwork];

        [asset loadTracksWithMediaType:AVMediaTypeAudio completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *trackErr) {
            AVAssetTrack *audioTrack = tracks.firstObject;
            if (!audioTrack) {
                NSError *error = trackErr ?: MIBridgeError(EINVAL, @"音声トラックが見つかりません。");
                if (completion) completion(nil, warning, error);
                return;
            }
            // Fragmented M4A can report twice the playable duration in the container.
            // Keep normal encoder padding and edit lists, but discard long empty tails.
            double playableDuration = durationSec;
            if ([ext isEqualToString:@"m4a"] && audioTrack.canProvideSampleCursors) {
                AVSampleCursor *last = [audioTrack makeSampleCursorAtLastSampleInDecodeOrder];
                if (last) {
                    double end = CMTimeGetSeconds(CMTimeAdd(last.presentationTimeStamp, last.currentSampleDuration));
                    if (isfinite(end) && end > 0 && (durationSec == 0 || durationSec - end > 1.0)) {
                        playableDuration = end;
                    }
                }
            }
            double bitRate = MAX(0.0, audioTrack.estimatedDataRate);
            double sampleRate = 0.0;
            for (id descObj in audioTrack.formatDescriptions) {
                CMFormatDescriptionRef fmt = (__bridge CMFormatDescriptionRef)descObj;
                const AudioStreamBasicDescription *asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt);
                if (asbd && asbd->mSampleRate > 0) {
                    sampleRate = asbd->mSampleRate;
                    break;
                }
            }
            if ((bitRate <= 0.0 || playableDuration != durationSec) && playableDuration > 0.0 && fileSize > 0) {
                bitRate = ((double)fileSize * 8.0) / playableDuration;
            }

            MITrackMetadata *meta = [[MITrackMetadata alloc] init];
            meta.title = title ?: @"Untitled";
            meta.artist = artist;
            meta.album = album;
            meta.albumArtist = albumArtist;
            meta.genre = genre;
            meta.composer = composer;
            meta.durationSeconds = playableDuration;
            meta.trackNumber = trackNum;
            meta.trackCount = trackTotal;
            meta.discNumber = discNum;
            meta.discCount = discTotal;
            meta.fileSize = fileSize;
            meta.bitRateBps = bitRate;
            meta.sampleRateHz = sampleRate;
            meta.year = year;
            meta.sourcePath = fileURL.path;
            meta.artworkJPEGData = normalizedArt;

            if (completion) completion(meta, warning, nil);
        }];
    }];
}

#if !MI_FILES_ONLY
+ (NSDictionary *)executeBatchImportWithTracks:(NSArray<MITrackMetadata *> *)tracks
                                        logger:(MILogger *)logger
                                      progress:(void (^)(NSUInteger, NSUInteger, MITrackMetadata *))progress {
    if (!tracks.count) {
        return @{ @"ok": @NO, @"error": @"インポートする曲が選択されていません。" };
    }

    [logger log:@"=== バッチインポート開始 (%lu曲) ===", (unsigned long)tracks.count];

    NSError *grantErr = nil;
    if (![self grantPathViaHotd0g:kMIMediaRootPath logger:logger outGrant:nil error:&grantErr]) {
        [logger log:@"[Import][中断] Mediaアクセス権取得失敗: %@", grantErr.localizedDescription];
        return @{
            @"ok": @NO,
            @"needsSiriGuidance": @YES,
            @"error": kMISiriGuidanceMessage
        };
    }

    NSError *locErr = nil;
    NSString *dbPath = [self locateMediaLibraryDBWithLogger:logger requireWrite:YES outStatus:nil error:&locErr];
    if (!dbPath) {
        [logger log:@"[Import][中断] DB特定/書込不可: %@", locErr.localizedDescription];
        return @{
            @"ok": @NO,
            @"needsSiriGuidance": @YES,
            @"error": locErr.localizedDescription ?: kMISiriGuidanceMessage
        };
    }

    NSString *mediaRoot = [self mediaRootFromDBPath:dbPath];

    // Backup ONCE per batch before any modification
    NSString *appVersion = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"1.0.0";
    NSError *backupErr = nil;
    MIBackupInfo *backup = [MIBackupManager backupDatabaseAtPath:dbPath
                                                     backupsRoot:[self backupsDirectory]
                                                      appVersion:appVersion
                                                    keepMaxCount:5
                                                          logger:logger
                                                           error:&backupErr];
    if (!backup) {
        [logger log:@"[Import][中断] バックアップ失敗: %@", backupErr.localizedDescription];
        return @{
            @"ok": @NO,
            @"needsSiriGuidance": @NO,
            @"error": @"ライブラリのバックアップ保存に失敗したため、取り込みを中止しました。ストレージの空き容量を確認してから再度お試しください。"
        };
    }

    MIMediaGrantBlock grantBlock = ^BOOL(NSString *p, NSError **err) {
        return [self grantPathViaHotd0g:p logger:logger outGrant:nil error:err];
    };

    NSString *roTempDir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"mi-ro-tmpl"];
    NSError *tmplErr = nil;
    MITemplateResolution *tmpl = [MIDBCore inspectTemplateForDatabaseAtPath:dbPath
                                                                tempCopyDir:roTempDir
                                                                  mediaRoot:mediaRoot
                                                                 grantBlock:grantBlock
                                                                     logger:logger
                                                                      error:&tmplErr];
    if (!tmpl) {
        [logger log:@"[Import][中断] テンプレート決定失敗: %@", tmplErr.localizedDescription];
        return @{
            @"ok": @NO,
            @"needsSiriGuidance": @NO,
            @"error": @"ミュージックライブラリに参照可能な楽曲が見つかりませんでした。純正ミュージックアプリに1曲以上ダウンロードしてから再度お試しください。"
        };
    }

    NSString *historyPath = [MIHistoryManager defaultHistoryFilePath];
    NSMutableArray<NSDictionary *> *perTrackResults = [NSMutableArray arrayWithCapacity:tracks.count];
    NSUInteger successCount = 0;
    NSUInteger failureCount = 0;

    for (NSUInteger i = 0; i < tracks.count; i++) {
        MITrackMetadata *meta = tracks[i];
        if (progress) {
            dispatch_async(dispatch_get_main_queue(), ^{
                progress(i + 1, tracks.count, meta);
            });
        }

        NSString *sourcePath = meta.sourcePath ?: @"";
        NSString *displayTitle = meta.title.length ? meta.title : (sourcePath.lastPathComponent.stringByDeletingPathExtension ?: @"無題");

        NSString *filename = nil;
        NSString *destPath = nil;
        NSError *copyErr = nil;
        if (![MIBackupManager copyMP3SafelyFromPath:sourcePath
                                  intoDestinationDir:tmpl.destinationDirectory
                                     createIfMissing:tmpl.usedFallback
                                          grantBlock:grantBlock
                                         outFilename:&filename
                                         outFullPath:&destPath
                                              logger:logger
                                               error:&copyErr]) {
            [logger log:@"[Import][個別失敗] (%lu/%lu) コピー失敗 \"%@\": %@",
             (unsigned long)(i + 1), (unsigned long)tracks.count, displayTitle, copyErr.localizedDescription];
            failureCount++;
            [perTrackResults addObject:@{
                @"ok": @NO,
                @"title": displayTitle,
                @"error": @"音声ファイルのコピーに失敗しました。ファイル形式や空き容量をご確認ください。"
            }];
            continue;
        }

        NSString *targetLocation = [MIDBCore deriveLocationFromTemplate:tmpl filename:filename];
        [logger log:@"[Import] (%lu/%lu) title=\"%@\" location=\"%@\"",
         (unsigned long)(i + 1), (unsigned long)tracks.count, displayTitle, targetLocation];

        MIDBInsertResult *dbRes = [MIDBCore insertTrackWithMetadata:meta
                                                       databasePath:dbPath
                                                     targetLocation:targetLocation
                                           preferredTemplateItemPID:tmpl.templateItemPID
                                               usedFallbackLocation:tmpl.usedFallback
                                                          mediaRoot:mediaRoot
                                                         grantBlock:grantBlock
                                              forceFailBeforeCommit:NO
                                                             logger:logger];
        if (!dbRes.succeeded) {
            [logger log:@"[Import][個別失敗] (%lu/%lu) DB登録失敗 \"%@\": %@",
             (unsigned long)(i + 1), (unsigned long)tracks.count, displayTitle, dbRes.errorMessage];
            [MIBackupManager removeFailedImportMP3AtPath:destPath logger:logger];
            failureCount++;
            [perTrackResults addObject:@{
                @"ok": @NO,
                @"title": displayTitle,
                @"error": @"ライブラリへの登録に失敗したため、この曲の取り込みを取り消しました。"
            }];
            continue;
        }

        MIHistoryEntry *hist = [[MIHistoryEntry alloc] init];
        hist.title = dbRes.verifiedTitle ?: displayTitle;
        hist.artist = meta.artist.length ? meta.artist : @"不明なアーティスト";
        hist.album = meta.album.length ? meta.album : @"不明なアルバム";
        hist.itemPID = dbRes.itemPID;
        hist.storedLocation = dbRes.storedLocation ?: targetLocation;
        hist.filePath = destPath;
        hist.importedAtEpoch = (int64_t)llround([[NSDate date] timeIntervalSince1970]);
        NSError *histErr = nil;
        if (![MIHistoryManager appendEntry:hist toPath:historyPath error:&histErr]) {
            [logger log:@"[History][警告] 履歴保存失敗: %@", histErr.localizedDescription];
        }

        successCount++;
        [perTrackResults addObject:@{
            @"ok": @YES,
            @"title": hist.title,
            @"itemPID": @(dbRes.itemPID),
            @"destPath": destPath ?: @"",
            @"storedLocation": hist.storedLocation,
            @"artworkRegistered": @(dbRes.artworkRegistered)
        }];
    }

    [logger log:@"=== バッチインポート完了: 成功=%lu 失敗=%lu ===", (unsigned long)successCount, (unsigned long)failureCount];
    return @{
        @"ok": @(successCount > 0),
        @"successCount": @(successCount),
        @"failureCount": @(failureCount),
        @"results": perTrackResults,
        @"backupDir": backup.directoryPath ?: @""
    };
}

+ (NSDictionary *)executeImportWithMetadata:(MITrackMetadata *)metadata
                              sourceMP3Path:(NSString *)sourceMP3Path
                                     logger:(MILogger *)logger {
    if (!metadata.sourcePath.length && sourceMP3Path.length) {
        metadata.sourcePath = sourceMP3Path;
    }
    NSDictionary *batch = [self executeBatchImportWithTracks:(metadata ? @[ metadata ] : @[])
                                                      logger:logger
                                                    progress:nil];
    NSArray *results = batch[@"results"];
    NSDictionary *first = results.firstObject;
    if (first && [first[@"ok"] boolValue]) {
        return first;
    }
    return @{
        @"ok": @NO,
        @"error": first[@"error"] ?: (batch[@"error"] ?: @"取り込みに失敗しました。")
    };
}

+ (BOOL)deleteHistoryEntry:(MIHistoryEntry *)entry
                    logger:(MILogger *)logger
          outSiriGuidance:(BOOL *)outSiriGuidance
                     error:(NSError **)error {
    if (outSiriGuidance) *outSiriGuidance = NO;
    if (!entry || entry.itemPID == 0) {
        if (error) *error = MIBridgeError(EINVAL, @"削除対象が見つかりませんでした。");
        return NO;
    }

    [logger log:@"=== インポート履歴削除開始: title=\"%@\" item_pid=%lld ===", entry.title, entry.itemPID];

    NSError *grantErr = nil;
    if (![self grantPathViaHotd0g:kMIMediaRootPath logger:logger outGrant:nil error:&grantErr]) {
        if (outSiriGuidance) *outSiriGuidance = YES;
        if (error) *error = MIBridgeError(10, kMISiriGuidanceMessage);
        return NO;
    }

    NSError *locErr = nil;
    NSString *dbPath = [self locateMediaLibraryDBWithLogger:logger requireWrite:YES outStatus:nil error:&locErr];
    if (!dbPath) {
        if (outSiriGuidance) *outSiriGuidance = YES;
        if (error) *error = MIBridgeError(11, locErr.localizedDescription ?: kMISiriGuidanceMessage);
        return NO;
    }

    NSString *appVersion = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"1.0.0";
    NSError *backupErr = nil;
    MIBackupInfo *backup = [MIBackupManager backupDatabaseAtPath:dbPath
                                                     backupsRoot:[self backupsDirectory]
                                                      appVersion:appVersion
                                                    keepMaxCount:5
                                                          logger:logger
                                                           error:&backupErr];
    if (!backup) {
        [logger log:@"[Delete][中断] バックアップ失敗: %@", backupErr.localizedDescription];
        if (error) *error = MIBridgeError(12, @"削除前のバックアップ保存に失敗したため、削除を中止しました。");
        return NO;
    }

    NSError *delErr = nil;
    if (![MIDBCore deleteTrackWithItemPID:entry.itemPID
                             databasePath:dbPath
                    forceFailBeforeCommit:NO
                                   logger:logger
                                    error:&delErr]) {
        [logger log:@"[Delete][失敗] DB削除エラー (履歴保持): %@", delErr.localizedDescription];
        if (error) *error = MIBridgeError(13, @"ライブラリからの削除に失敗しました。データは変更されていません。");
        return NO;
    }

    // DB deletion succeeded: delete copied file best-effort and remove history entry
    if (entry.filePath.length) {
        NSString *parent = [entry.filePath stringByDeletingLastPathComponent];
        if (parent.length && access(parent.fileSystemRepresentation, W_OK) != 0) {
            [self grantPathViaHotd0g:parent logger:logger outGrant:nil error:nil];
        }
        if ([[NSFileManager defaultManager] fileExistsAtPath:entry.filePath]) {
            if (unlink(entry.filePath.fileSystemRepresentation) == 0) {
                [logger log:@"[Delete] 楽曲ファイル削除完了: %@", entry.filePath];
            } else {
                [logger log:@"[Delete][警告] 楽曲ファイル削除失敗 (%@): %s", entry.filePath, strerror(errno)];
            }
        }
    }

    NSError *histErr = nil;
    if (![MIHistoryManager removeEntryWithItemPID:entry.itemPID
                                        fromPath:[MIHistoryManager defaultHistoryFilePath]
                                           error:&histErr]) {
        [logger log:@"[Delete][警告] 履歴ファイル更新失敗: %@", histErr.localizedDescription];
    }

    [logger log:@"=== インポート履歴削除完了: item_pid=%lld ===", entry.itemPID];
    return YES;
}

+ (nullable MIBackupInfo *)latestBackupWithLogger:(MILogger *)logger error:(NSError **)error {
    return [MIBackupManager latestBackupInRoot:[self backupsDirectory] logger:logger error:error];
}

+ (BOOL)restoreLatestBackupWithLogger:(MILogger *)logger
                      outRestoredInfo:(MIBackupInfo **)outInfo
                  outIntegritySummary:(NSString **)outIntegrity
                                error:(NSError **)error {
    [logger log:@"=== バックアップ復元開始 ==="];
    MIBackupInfo *latest = [MIBackupManager latestBackupInRoot:[self backupsDirectory] logger:logger error:error];
    if (!latest) {
        [logger log:@"[Restore][失敗] 有効なバックアップなし"];
        return NO;
    }

    MIMediaGrantBlock grantBlock = ^BOOL(NSString *p, NSError **err) {
        return [self grantPathViaHotd0g:p logger:logger outGrant:nil error:err];
    };

    if (![MIBackupManager restoreBackup:latest grantBlock:grantBlock logger:logger error:error]) {
        [logger log:@"[Restore][失敗] %@", (error && *error) ? (*error).localizedDescription : @"unknown"];
        return NO;
    }

    NSString *dbPath = nil;
    for (MIBackupFileEntry *e in latest.files) {
        if ([e.filename hasSuffix:@".sqlitedb"]) {
            dbPath = e.originalPath;
            break;
        }
    }
    NSString *ic = @"skipped";
    if (dbPath.length) {
        NSError *icErr = nil;
        NSString *res = [MIDBCore integrityCheckDatabaseAtPath:dbPath
                                                   tempCopyDir:[NSTemporaryDirectory() stringByAppendingPathComponent:@"mi-ro-restore"]
                                                         error:&icErr];
        ic = res ?: @"error";
        [logger log:@"[Restore] integrity_check -> %@", ic];
    }

    if (outInfo) *outInfo = latest;
    if (outIntegrity) *outIntegrity = ic;
    [logger log:@"=== バックアップ復元完了 (%@) ===", latest.timestamp];
    return YES;
}

+ (MIDiagnosticsReport *)runReadOnlyDiagnosticsWithSigningInfo:(nullable MISigningInfo *)signingInfo {
    NSString *appVersion = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"1.0.1";
    NSArray<MIHistoryEntry *> *history = [MIHistoryManager loadEntriesFromPath:[MIHistoryManager defaultHistoryFilePath]];
    MISigningInfo *resolvedSigning = signingInfo ?: [MISigningDetector detectCurrentAppSigningWithLogger:nil];

    NSError *grantErr = nil;
    if (![self grantPathViaHotd0g:kMIMediaRootPath logger:nil outGrant:nil error:&grantErr]) {
        NSString *msg = @"ミュージックライブラリへのアクセス権を取得できませんでした。設定で Siri がオンになっているかご確認ください。";
        return [MIDiagnostics inspectHistoryEntries:history
                                     databasePath:nil
                                      tempCopyDir:nil
                            preflightErrorMessage:msg
                                       appVersion:appVersion
                                      signingInfo:resolvedSigning];
    }

    NSError *locErr = nil;
    NSString *dbPath = [self locateMediaLibraryDBWithLogger:nil requireWrite:NO outStatus:nil error:&locErr];
    if (!dbPath.length) {
        // Fallback read-only grant attempt for iTunes directory / MediaLibrary.sqlitedb if it exists
        NSDictionary *st = hd_status(kMIExpectedDBPath);
        if ([st[@"exists"] boolValue] && ![st[@"readable"] boolValue]) {
            [self grantPathViaHotd0g:[kMIExpectedDBPath stringByDeletingLastPathComponent] logger:nil outGrant:nil error:nil];
            [self grantPathViaHotd0g:kMIExpectedDBPath logger:nil outGrant:nil error:nil];
            st = hd_status(kMIExpectedDBPath);
            if ([st[@"readable"] boolValue]) {
                dbPath = kMIExpectedDBPath;
            }
        }
    }

    if (!dbPath.length) {
        NSString *msg = locErr.localizedDescription.length
            ? locErr.localizedDescription
            : @"ミュージックライブラリ (MediaLibrary.sqlitedb) に到達できませんでした。";
        return [MIDiagnostics inspectHistoryEntries:history
                                     databasePath:nil
                                      tempCopyDir:nil
                            preflightErrorMessage:msg
                                       appVersion:appVersion
                                      signingInfo:resolvedSigning];
    }

    NSString *roTempDir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"mi-ro-diag"];
    return [MIDiagnostics inspectHistoryEntries:history
                                 databasePath:dbPath
                                  tempCopyDir:roTempDir
                        preflightErrorMessage:nil
                                   appVersion:appVersion
                                  signingInfo:resolvedSigning];
}

+ (BOOL)restoreDiagnosticCandidates:(NSArray<MIDetectedCandidateItem *> *)candidates
                      outAddedCount:(NSUInteger *)outAddedCount
                              error:(NSError **)error {
    return [MIDiagnostics restoreCandidates:candidates
                            intoHistoryPath:[MIHistoryManager defaultHistoryFilePath]
                              outAddedCount:outAddedCount
                                      error:error];
}
#endif

@end
