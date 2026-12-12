/*
 * MusicImporter - Provisioning profile & SecTask signing detector (Foundation only)
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import <Foundation/Foundation.h>
#import "MILogger.h"

NS_ASSUME_NONNULL_BEGIN

typedef enum : NSInteger {
    MISigningTypeDevelopment = 0,
    MISigningTypeDistribution = 1,
    MISigningTypeOther = 2
} MISigningType;

@interface MISigningInfo : NSObject {
    MISigningType _signingType;
    NSString *_signingLabel;
    NSString *_detailSummary;
    BOOL _hasEmbeddedProfile;
    BOOL _hasProvisionedDevices;
    BOOL _provisionsAllDevices;
    BOOL _hasGetTaskAllowKey;
    BOOL _getTaskAllowValue;
    NSString *_applicationIdentifier;
    NSString *_teamIdentifier;
    NSString *_profileName;
    NSDate *_expirationDate;
}
@property (nonatomic, assign) MISigningType signingType;
@property (nonatomic, copy) NSString *signingLabel;
@property (nonatomic, copy) NSString *detailSummary;
@property (nonatomic, assign) BOOL hasEmbeddedProfile;
@property (nonatomic, assign) BOOL hasProvisionedDevices;
@property (nonatomic, assign) BOOL provisionsAllDevices;
@property (nonatomic, assign) BOOL hasGetTaskAllowKey;
@property (nonatomic, assign) BOOL getTaskAllowValue;
@property (nonatomic, copy, nullable) NSString *applicationIdentifier;
@property (nonatomic, copy, nullable) NSString *teamIdentifier;
@property (nonatomic, copy, nullable) NSString *profileName;
@property (nonatomic, strong, nullable) NSDate *expirationDate;
@end

@interface MISigningDetector : NSObject

/// Extracts XML plist from CMS-wrapped embedded.mobileprovision bytes (or plain plist bytes).
+ (nullable NSDictionary *)parseMobileProvisionData:(nullable NSData *)rawData;

/// Reads live SecTask entitlements (get-task-allow, application-identifier, com.apple.developer.team-identifier)
/// dynamically via Security.framework if available on runtime OS.
+ (NSDictionary *)readSelfSecTaskEntitlements;

/// Classifies signing type from parsed profile dictionary and SecTask entitlements dictionary.
+ (MISigningInfo *)classifyWithProfileDictionary:(nullable NSDictionary *)profile
                                    entitlements:(nullable NSDictionary *)entitlements;

/// Detects current app's signing type and logs details internally (no UI exposure).
+ (MISigningInfo *)detectCurrentAppSigningWithLogger:(nullable MILogger *)logger;

@end

NS_ASSUME_NONNULL_END
