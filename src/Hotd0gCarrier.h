/*
 * MusicImporter - Pure-Foundation bookmark binary helpers & FPCarrier fallback
 * Copyright (C) 2026 Katuneko (GPL-3.0)
 *
 * Adapted from hotd0g (by Simon Münch / lostfnm) and ForceDuoApp's local `.carrier`
 * fallback pattern (https://github.com/34306/ForceDuoApp, GPL-3.0).
 */

#import <Foundation/Foundation.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

typedef NSDictionary * _Nullable (^HDCarrierGrantBlock)(NSString *path);
typedef NSData * _Nullable (^HDCarrierBookmarkBlock)(NSString *path, NSString * _Nullable * _Nullable outErr);
typedef void (^HDCarrierLogBlock)(NSString *line);

@interface HDCarrierResult : NSObject {
    NSData *_bookmarkData;
    NSString *_blob;
    NSString *_domain;
    NSString *_source;
    NSString *_carrierFilePath;
    NSString *_errorMessage;
    NSString *_errorDomain;
    NSInteger _errorCode;
}
@property (nonatomic, strong, nullable) NSData *bookmarkData;
@property (nonatomic, copy, nullable) NSString *blob;
@property (nonatomic, copy, nullable) NSString *domain;
@property (nonatomic, copy) NSString *source;
@property (nonatomic, copy, nullable) NSString *carrierFilePath;
@property (nonatomic, copy, nullable) NSString *errorMessage;
@property (nonatomic, copy, nullable) NSString *errorDomain;
@property (nonatomic, assign) NSInteger errorCode;
@end

uint32_t HDBMRead32(NSData * _Nullable d, NSUInteger off, BOOL *ok);
NSData * _Nullable HDBMRecordFor(NSData * _Nullable bm, uint32_t key, uint32_t * _Nullable outType);
NSData * _Nullable HDRebuildBookmarkWithKey(NSData * _Nullable src,
                                            uint32_t key,
                                            NSData * _Nullable newRec,
                                            uint32_t newType,
                                            BOOL drop,
                                            NSString * _Nullable * _Nullable outErr);

@interface HDCarrierResolver : NSObject

+ (nullable HDCarrierResult *)resolveCarrierWithCloudDocsGrantBlock:(nullable HDCarrierGrantBlock)grantBlock
                                                      bookmarkBlock:(HDCarrierBookmarkBlock)bookmarkBlock
                                                 documentsDirectory:(nullable NSString *)documentsDir
                                                           logBlock:(nullable HDCarrierLogBlock)logBlock
                                                     outLastFailure:(HDCarrierResult * _Nullable * _Nullable)outFailure;

@end

NS_ASSUME_NONNULL_END
