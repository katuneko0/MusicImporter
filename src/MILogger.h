/*
 * MusicImporter - Thread-safe persistent logger (Foundation only)
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import <Foundation/Foundation.h>
#include <pthread.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^MILogLineCallback)(NSString *formattedLine);

@interface MILogger : NSObject {
    pthread_mutex_t _mutex;
    NSString *_logFilePath;
    NSMutableString *_buffer;
    MILogLineCallback _callback;
}

@property (nonatomic, copy, nullable, readonly) NSString *logFilePath;

+ (instancetype)sharedLogger;
- (instancetype)initWithLogFilePath:(nullable NSString *)path;

- (void)setLineCallback:(nullable MILogLineCallback)callback;
- (void)log:(NSString *)format, ... NS_FORMAT_FUNCTION(1, 2);
- (void)logRawLine:(NSString *)line;
- (NSString *)allText;
- (void)clearMemoryBuffer;

@end

NSString *MIFormatTimestampForFilename(void);

NS_ASSUME_NONNULL_END
