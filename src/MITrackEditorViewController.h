/*
 * MusicImporter - Per-track metadata & artwork editor screen
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import <UIKit/UIKit.h>
#import "MITypes.h"

NS_ASSUME_NONNULL_BEGIN

@interface MITrackEditorViewController : UIViewController

- (instancetype)initWithTrack:(MITrackMetadata *)track
                       onSave:(void (^)(MITrackMetadata *updatedTrack))onSave;

@end

NS_ASSUME_NONNULL_END
