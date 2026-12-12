/*
 * MusicImporter - Non-jailbreak stock Music library prototype importer
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import "MITypes.h"

@implementation MITrackMetadata
@synthesize title = _title;
@synthesize artist = _artist;
@synthesize album = _album;
@synthesize albumArtist = _albumArtist;
@synthesize genre = _genre;
@synthesize composer = _composer;
@synthesize durationSeconds = _durationSeconds;
@synthesize trackNumber = _trackNumber;
@synthesize trackCount = _trackCount;
@synthesize discNumber = _discNumber;
@synthesize discCount = _discCount;
@synthesize fileSize = _fileSize;
@synthesize bitRateBps = _bitRateBps;
@synthesize sampleRateHz = _sampleRateHz;
@synthesize year = _year;
@synthesize sourcePath = _sourcePath;
@synthesize artworkJPEGData = _artworkJPEGData;
@end

@implementation MITemplateResolution
@synthesize templateItemPID = _templateItemPID;
@synthesize templateTitle = _templateTitle;
@synthesize templateLocation = _templateLocation;
@synthesize baseLocationPath = _baseLocationPath;
@synthesize baseLocationID = _baseLocationID;
@synthesize remoteLocationID = _remoteLocationID;
@synthesize resolvedTemplateFilePath = _resolvedTemplateFilePath;
@synthesize destinationDirectory = _destinationDirectory;
@synthesize mediaRoot = _mediaRoot;
@synthesize usedFallback = _usedFallback;
@synthesize candidatesTried = _candidatesTried;
@end

@implementation MIDBInsertResult
@synthesize succeeded = _succeeded;
@synthesize itemPID = _itemPID;
@synthesize storedLocation = _storedLocation;
@synthesize verifiedTitle = _verifiedTitle;
@synthesize integrityCheckResult = _integrityCheckResult;
@synthesize errorMessage = _errorMessage;
@synthesize warnings = _warnings;
@synthesize skippedTables = _skippedTables;
@synthesize untouchedTables = _untouchedTables;
@synthesize albumReused = _albumReused;
@synthesize artistReused = _artistReused;
@synthesize ftsUpdated = _ftsUpdated;
@synthesize artworkRegistered = _artworkRegistered;
@synthesize artworkFilePath = _artworkFilePath;
@end
