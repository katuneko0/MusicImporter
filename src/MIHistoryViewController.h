/*
 * MusicImporter - Import history view controller
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import <UIKit/UIKit.h>
#import "MILogger.h"
#import "MISigningDetector.h"

NS_ASSUME_NONNULL_BEGIN

@interface MIHistoryViewController : UIViewController

- (instancetype)initWithLogger:(nullable MILogger *)logger
                     workQueue:(dispatch_queue_t)workQueue;

- (instancetype)initWithLogger:(nullable MILogger *)logger
                     workQueue:(dispatch_queue_t)workQueue
                   signingInfo:(nullable MISigningInfo *)signingInfo;

@end

NS_ASSUME_NONNULL_END
