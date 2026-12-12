/*
 * MusicImporter - Thread-safe persistent logger (Foundation only)
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import "MILogger.h"
#include <stdarg.h>
#include <stdio.h>
#include <sys/time.h>
#include <time.h>

NSString *MIFormatTimestampForFilename(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    struct tm tm_now;
    localtime_r(&tv.tv_sec, &tm_now);
    int ms = (int)(tv.tv_usec / 1000);
    char buf[40];
    snprintf(buf, sizeof(buf), "%04d%02d%02d-%02d%02d%02d-%03d",
             tm_now.tm_year + 1900, tm_now.tm_mon + 1, tm_now.tm_mday,
             tm_now.tm_hour, tm_now.tm_min, tm_now.tm_sec, ms);
    return [NSString stringWithUTF8String:buf];
}

@implementation MILogger
@synthesize logFilePath = _logFilePath;

+ (instancetype)sharedLogger {
    static MILogger *shared = nil;
    static pthread_mutex_t initMutex = PTHREAD_MUTEX_INITIALIZER;
    pthread_mutex_lock(&initMutex);
    if (!shared) {
        NSArray<NSString *> *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        NSString *docDir = docs.firstObject;
        NSString *logPath = docDir ? [docDir stringByAppendingPathComponent:@"import-log.txt"] : nil;
        shared = [[MILogger alloc] initWithLogFilePath:logPath];
    }
    pthread_mutex_unlock(&initMutex);
    return shared;
}

- (instancetype)initWithLogFilePath:(NSString *)path {
    self = [super init];
    if (self) {
        pthread_mutex_init(&_mutex, NULL);
        _logFilePath = [path copy];
        _buffer = [[NSMutableString alloc] init];
        if (_logFilePath.length > 0) {
            NSString *parent = [_logFilePath stringByDeletingLastPathComponent];
            [[NSFileManager defaultManager] createDirectoryAtPath:parent
                                      withIntermediateDirectories:YES
                                                       attributes:nil
                                                            error:NULL];
        }
    }
    return self;
}

- (void)dealloc {
    pthread_mutex_destroy(&_mutex);
#if !__has_feature(objc_arc)
    [super dealloc];
#endif
}

- (void)setLineCallback:(MILogLineCallback)callback {
    pthread_mutex_lock(&_mutex);
    _callback = [callback copy];
    pthread_mutex_unlock(&_mutex);
}

- (void)log:(NSString *)format, ... {
    if (!format) return;
    va_list ap;
    va_start(ap, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:ap];
    va_end(ap);
    [self logRawLine:msg];
}

- (void)logRawLine:(NSString *)line {
    if (!line) return;
    struct timeval tv;
    gettimeofday(&tv, NULL);
    struct tm tm_now;
    localtime_r(&tv.tv_sec, &tm_now);
    int ms = (int)(tv.tv_usec / 1000);
    char ts[32];
    snprintf(ts, sizeof(ts), "%04d-%02d-%02d %02d:%02d:%02d.%03d",
             tm_now.tm_year + 1900, tm_now.tm_mon + 1, tm_now.tm_mday,
             tm_now.tm_hour, tm_now.tm_min, tm_now.tm_sec, ms);

    NSString *formatted = [NSString stringWithFormat:@"[%s] %@", ts, line];

    MILogLineCallback cb = nil;
    pthread_mutex_lock(&_mutex);
    [_buffer appendString:formatted];
    [_buffer appendString:@"\n"];
    if (_logFilePath.length > 0) {
        FILE *fp = fopen(_logFilePath.fileSystemRepresentation, "a");
        if (fp) {
            const char *utf8 = formatted.UTF8String;
            if (utf8) {
                fprintf(fp, "%s\n", utf8);
            }
            fflush(fp);
            fclose(fp);
        }
    }
    cb = _callback;
    pthread_mutex_unlock(&_mutex);

    if (cb) {
        cb(formatted);
    }
}

- (NSString *)allText {
    pthread_mutex_lock(&_mutex);
    NSString *copy = [_buffer copy];
    pthread_mutex_unlock(&_mutex);
    return copy ?: @"";
}

- (void)clearMemoryBuffer {
    pthread_mutex_lock(&_mutex);
    [_buffer setString:@""];
    pthread_mutex_unlock(&_mutex);
}

@end
