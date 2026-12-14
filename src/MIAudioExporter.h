// MusicImporter - Export edited audio to Files (GPL-3.0).

#import "MITypes.h"

@interface MIAudioExporter : NSObject
+ (void)exportTrack:(MITrackMetadata *)track
          directory:(NSURL *)directory
         completion:(void (^)(NSURL *url, NSError *error))completion;
@end
