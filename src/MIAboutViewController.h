/*
 * MusicImporter - About & License screen
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import <UIKit/UIKit.h>
#import "MISigningDetector.h"

NS_ASSUME_NONNULL_BEGIN

@interface MIAboutViewController : UIViewController

- (instancetype)initWithSigningInfo:(nullable MISigningInfo *)signingInfo;
- (instancetype)initWithSigningInfo:(nullable MISigningInfo *)signingInfo
                          workQueue:(nullable dispatch_queue_t)workQueue;

@end

NS_ASSUME_NONNULL_END
