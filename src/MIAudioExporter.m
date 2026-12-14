// MusicImporter - Export edited audio to Files (GPL-3.0).

#import "MIAudioExporter.h"
#import <AVFoundation/AVFoundation.h>

@implementation MIAudioExporter

// iTunes trkn and disk atoms store a reserved word, index and total in big endian.
static NSData *MINumberPair(NSInteger number, NSInteger total, BOOL isDisc) {
    if (!number && !total) return nil;
    uint16_t words[] = {0, CFSwapInt16HostToBig(number), CFSwapInt16HostToBig(total), 0};
    return [NSData dataWithBytes:words length:(isDisc ? 3 : 4) * sizeof(uint16_t)];
}

+ (NSArray<AVMetadataItem *> *)metadataForTrack:(MITrackMetadata *)track {
    NSMutableArray *items = [NSMutableArray array];
    void (^add)(AVMetadataIdentifier, id, CFStringRef) = ^(AVMetadataIdentifier key, id value, CFStringRef type) {
        if (![value length]) return;
        AVMutableMetadataItem *item = [AVMutableMetadataItem metadataItem];
        item.identifier = key;
        item.value = value;
        item.dataType = (__bridge NSString *)type;
        [items addObject:item];
    };
    CFStringRef text = kCMMetadataBaseDataType_UTF8;
    add(AVMetadataIdentifieriTunesMetadataSongName, track.title, text);
    add(AVMetadataIdentifieriTunesMetadataArtist, track.artist, text);
    add(AVMetadataIdentifieriTunesMetadataAlbum, track.album, text);
    add(AVMetadataIdentifieriTunesMetadataAlbumArtist, track.albumArtist.length ? track.albumArtist : track.artist, text);
    add(AVMetadataIdentifieriTunesMetadataComposer, track.composer, text);
    add(AVMetadataIdentifieriTunesMetadataUserGenre, track.genre, text);
    if (track.year) add(AVMetadataIdentifieriTunesMetadataReleaseDate, @(track.year).stringValue, text);
    add(AVMetadataIdentifieriTunesMetadataCoverArt, track.artworkJPEGData, kCMMetadataBaseDataType_JPEG);
    add(AVMetadataIdentifieriTunesMetadataTrackNumber, MINumberPair(track.trackNumber, track.trackCount, NO),
        kCMMetadataBaseDataType_RawData);
    add(AVMetadataIdentifieriTunesMetadataDiscNumber, MINumberPair(track.discNumber, track.discCount, YES),
        kCMMetadataBaseDataType_RawData);
    return items;
}

+ (NSURL *)outputURLForTitle:(NSString *)title directory:(NSURL *)directory {
    NSCharacterSet *invalid = [NSCharacterSet characterSetWithCharactersInString:@"/:\r\n"];
    NSString *name = [[title componentsSeparatedByCharactersInSet:invalid] componentsJoinedByString:@"-"];
    name = [name stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" ."]];
    // Leave room for a suffix, file extension and Unicode normalization.
    NSUInteger length = [name lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (length > 180) {
        char buffer[180];
        NSRange remaining;
        [name getBytes:buffer maxLength:sizeof(buffer) usedLength:NULL encoding:NSUTF8StringEncoding options:0
                 range:NSMakeRange(0, name.length) remainingRange:&remaining];
        name = [name substringToIndex:remaining.location];
    }
    if (!name.length) name = @"無題";
    NSURL *url = [directory URLByAppendingPathComponent:[name stringByAppendingPathExtension:@"m4a"]];
    for (NSUInteger i = 2; [NSFileManager.defaultManager fileExistsAtPath:url.path]; i++) {
        NSString *candidate = [NSString stringWithFormat:@"%@ (%lu).m4a", name, (unsigned long)i];
        url = [directory URLByAppendingPathComponent:candidate];
    }
    return url;
}

+ (void)exportTrack:(MITrackMetadata *)track
          directory:(NSURL *)directory
         completion:(void (^)(NSURL *, NSError *))completion {
    NSError *error = nil;
    if (![NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:&error]) {
        completion(nil, error);
        return;
    }
    NSURL *source = [NSURL fileURLWithPath:track.sourcePath];
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:source options:nil];
    AVAssetExportSession *session = nil;
    if ([source.pathExtension.lowercaseString isEqualToString:@"m4a"]) {
        session = [AVAssetExportSession exportSessionWithAsset:asset presetName:AVAssetExportPresetPassthrough];
    }
    if (![session.supportedFileTypes containsObject:AVFileTypeAppleM4A]) {
        session = [AVAssetExportSession exportSessionWithAsset:asset presetName:AVAssetExportPresetAppleM4A];
    }
    if (!session) {
        completion(nil, [NSError errorWithDomain:AVFoundationErrorDomain code:AVErrorExportFailed
                                        userInfo:@{NSLocalizedDescriptionKey: @"M4A に変換できない音声です。"}]);
        return;
    }
    NSURL *url = [self outputURLForTitle:track.title directory:directory];
    session.outputURL = url;
    session.outputFileType = AVFileTypeAppleM4A;
    session.metadata = [self metadataForTrack:track];
    [session exportAsynchronouslyWithCompletionHandler:^{
        if (session.status == AVAssetExportSessionStatusCompleted) {
            completion(url, nil);
        } else {
            completion(nil, session.error);
        }
    }];
}
@end
