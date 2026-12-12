/*
 * MusicImporter - Non-jailbreak stock Music library prototype importer
 * Copyright (C) 2026 Katuneko
 *
 * Incorporates hotd0g by lostfnm / Simon Münch (GPL-3.0).
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import <Foundation/Foundation.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

@interface MITrackMetadata : NSObject {
    NSString *_title;
    NSString *_artist;
    NSString *_album;
    NSString *_albumArtist;
    NSString *_genre;
    NSString *_composer;
    double _durationSeconds;
    NSInteger _trackNumber;
    NSInteger _trackCount;
    NSInteger _discNumber;
    NSInteger _discCount;
    unsigned long long _fileSize;
    double _bitRateBps;
    double _sampleRateHz;
    NSInteger _year;
    NSString *_sourcePath;
    NSData *_artworkJPEGData;
}
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy, nullable) NSString *artist;
@property (nonatomic, copy, nullable) NSString *album;
@property (nonatomic, copy, nullable) NSString *albumArtist;
@property (nonatomic, copy, nullable) NSString *genre;
@property (nonatomic, copy, nullable) NSString *composer;
@property (nonatomic, assign) double durationSeconds;
@property (nonatomic, assign) NSInteger trackNumber;
@property (nonatomic, assign) NSInteger trackCount;
@property (nonatomic, assign) NSInteger discNumber;
@property (nonatomic, assign) NSInteger discCount;
@property (nonatomic, assign) unsigned long long fileSize;
@property (nonatomic, assign) double bitRateBps;
@property (nonatomic, assign) double sampleRateHz;
@property (nonatomic, assign) NSInteger year;
@property (nonatomic, copy, nullable) NSString *sourcePath;
@property (nonatomic, strong, nullable) NSData *artworkJPEGData;
@end

@interface MITemplateResolution : NSObject {
    int64_t _templateItemPID;
    NSString *_templateTitle;
    NSString *_templateLocation;
    NSString *_baseLocationPath;
    int64_t _baseLocationID;
    int64_t _remoteLocationID;
    NSString *_resolvedTemplateFilePath;
    NSString *_destinationDirectory;
    NSString *_mediaRoot;
    BOOL _usedFallback;
    NSArray<NSString *> *_candidatesTried;
}
@property (nonatomic, assign) int64_t templateItemPID;
@property (nonatomic, copy, nullable) NSString *templateTitle;
@property (nonatomic, copy, nullable) NSString *templateLocation;
@property (nonatomic, copy, nullable) NSString *baseLocationPath;
@property (nonatomic, assign) int64_t baseLocationID;
@property (nonatomic, assign) int64_t remoteLocationID;
@property (nonatomic, copy, nullable) NSString *resolvedTemplateFilePath;
@property (nonatomic, copy, nullable) NSString *destinationDirectory;
@property (nonatomic, copy, nullable) NSString *mediaRoot;
@property (nonatomic, assign) BOOL usedFallback;
@property (nonatomic, strong) NSArray<NSString *> *candidatesTried;
@end

@interface MIDBInsertResult : NSObject {
    BOOL _succeeded;
    int64_t _itemPID;
    NSString *_storedLocation;
    NSString *_verifiedTitle;
    NSString *_integrityCheckResult;
    NSString *_errorMessage;
    NSArray<NSString *> *_warnings;
    NSArray<NSString *> *_skippedTables;
    NSArray<NSString *> *_untouchedTables;
    BOOL _albumReused;
    BOOL _artistReused;
    BOOL _ftsUpdated;
    BOOL _artworkRegistered;
    NSString *_artworkFilePath;
}
@property (nonatomic, assign) BOOL succeeded;
@property (nonatomic, assign) int64_t itemPID;
@property (nonatomic, copy, nullable) NSString *storedLocation;
@property (nonatomic, copy, nullable) NSString *verifiedTitle;
@property (nonatomic, copy, nullable) NSString *integrityCheckResult;
@property (nonatomic, copy, nullable) NSString *errorMessage;
@property (nonatomic, strong) NSArray<NSString *> *warnings;
@property (nonatomic, strong) NSArray<NSString *> *skippedTables;
@property (nonatomic, strong) NSArray<NSString *> *untouchedTables;
@property (nonatomic, assign) BOOL albumReused;
@property (nonatomic, assign) BOOL artistReused;
@property (nonatomic, assign) BOOL ftsUpdated;
@property (nonatomic, assign) BOOL artworkRegistered;
@property (nonatomic, copy, nullable) NSString *artworkFilePath;
@end

NS_ASSUME_NONNULL_END
