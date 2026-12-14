// MusicImporter - Files edition history (GPL-3.0).

#import <UIKit/UIKit.h>
#import "MITypes.h"

@interface MIFileHistoryViewController : UITableViewController
+ (BOOL)recordSavedTracks:(NSArray<MITrackMetadata *> *)tracks error:(NSError **)error;
@end
