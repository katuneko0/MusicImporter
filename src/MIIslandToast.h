/*
 * MusicImporter - UIKit Dynamic Island / Notch / Banner toast presenter (iOS 16.0+, Objective-C)
 *
 * Inspired by and ported conceptually to pure UIKit from:
 * MAks10-10/Dynamic-Island-Toast (https://github.com/MAks10-10/Dynamic-Island-Toast)
 * Copyright (c) 2026 DynamicIslandToast contributors (MIT License).
 * Objective-C port adapted from PuniPuniClient/IslandToast.swift for MusicImporter.
 */

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MIIslandToastType) {
    MIIslandToastTypeSuccess = 0,
    MIIslandToastTypeError,
    MIIslandToastTypeInfo,
    MIIslandToastTypeWarning
};

@interface MIIslandToast : NSObject

/// Presents a toast using adaptive duration (2.5s base, +0.04s per char over 40, capped at 6.0s).
+ (void)showType:(MIIslandToastType)type
           title:(NSString *)title
         message:(NSString *)message;

/// Presents a toast with an explicit duration in seconds (pass <= 0 for adaptive duration).
+ (void)showType:(MIIslandToastType)type
           title:(NSString *)title
         message:(NSString *)message
        duration:(NSTimeInterval)duration;

/// Manually dismisses any currently visible toast.
+ (void)dismiss;

@end

NS_ASSUME_NONNULL_END
