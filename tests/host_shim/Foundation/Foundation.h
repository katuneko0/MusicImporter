/*
 * Host-testing Foundation compatibility shim for Linux x86_64
 * Compiles the exact Objective-C Foundation+sqlite3 core sources natively on Linux.
 */
#ifndef HOST_FOUNDATION_H
#define HOST_FOUNDATION_H

#import <objc/runtime.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <limits.h>
#include <pthread.h>

#ifdef nil
#undef nil
#endif
#define nil ((void *)0)

#ifndef NS_ASSUME_NONNULL_BEGIN
#define NS_ASSUME_NONNULL_BEGIN _Pragma("clang assume_nonnull begin")
#define NS_ASSUME_NONNULL_END   _Pragma("clang assume_nonnull end")
#endif
#ifndef NS_FORMAT_FUNCTION
#define NS_FORMAT_FUNCTION(F, A)
#endif
#ifndef __unsafe_unretained
#define __unsafe_unretained
#endif

typedef unsigned long NSUInteger;
typedef long NSInteger;
typedef double NSTimeInterval;
#ifndef NSIntegerMax
#define NSIntegerMax LONG_MAX
#endif
#ifndef YES
#define YES ((BOOL)1)
#define NO  ((BOOL)0)
#endif

typedef struct _NSRange {
    NSUInteger location;
    NSUInteger length;
} NSRange;

static inline NSRange NSMakeRange(NSUInteger loc, NSUInteger len) {
    NSRange r = { loc, len };
    return r;
}

enum { NSNotFound = NSIntegerMax };

typedef enum : NSInteger {
    NSOrderedAscending = -1L,
    NSOrderedSame = 0,
    NSOrderedDescending = 1L
} NSComparisonResult;

typedef unsigned long NSStringCompareOptions;
enum {
    NSCaseInsensitiveSearch = 1,
    NSLiteralSearch = 2
};

typedef unsigned long NSStringEncoding;
enum {
    NSUTF8StringEncoding = 4
};

typedef unsigned long NSPropertyListFormat;
enum {
    NSPropertyListXMLFormat_v1_0 = 100
};

typedef unsigned long NSPropertyListMutabilityOptions;
enum {
    NSPropertyListImmutable = 0
};

typedef unsigned long NSSearchPathDirectory;
enum {
    NSDocumentDirectory = 9
};
typedef unsigned long NSSearchPathDomainMask;
enum {
    NSUserDomainMask = 1
};

typedef struct {
    unsigned long state;
    id __unsafe_unretained *itemsPtr;
    unsigned long *mutationsPtr;
    unsigned long extra[5];
} NSFastEnumerationState;

@class NSString, NSMutableString, NSNumber, NSData, NSDate, NSError, NSCharacterSet, NSFileManager;

typedef uint16_t unichar;

@protocol NSCopying
- (id)copyWithZone:(void *)zone;
@end

@protocol NSFastEnumeration
- (NSUInteger)countByEnumeratingWithState:(NSFastEnumerationState *)state
                                  objects:(id __unsafe_unretained [])buffer
                                    count:(NSUInteger)len;
@end

@interface NSObject {
    Class isa;
}
+ (Class)class;
- (Class)class;
+ (instancetype)alloc;
- (instancetype)init;
+ (instancetype)new;
- (id)copy;
- (id)mutableCopy;
- (id)retain;
- (oneway void)release;
- (id)autorelease;
- (void)dealloc;
- (BOOL)isEqual:(id)object;
- (NSUInteger)hash;
- (BOOL)isKindOfClass:(Class)aClass;
@end

@interface NSAutoreleasePool : NSObject
- (void)drain;
@end

@interface NSArray<ObjectType> : NSObject <NSCopying, NSFastEnumeration> {
@protected
    id *_items;
    NSUInteger _count;
    NSUInteger _cap;
}
@property (readonly) NSUInteger count;
@property (readonly, nullable) id firstObject;
@property (readonly, nullable) id lastObject;
+ (instancetype)array;
+ (instancetype)arrayWithObject:(ObjectType)anObject;
+ (instancetype)arrayWithObjects:(const ObjectType [])objects count:(NSUInteger)cnt;
- (ObjectType)objectAtIndex:(NSUInteger)index;
- (ObjectType)objectAtIndexedSubscript:(NSUInteger)idx;
- (BOOL)containsObject:(ObjectType)anObject;
- (NSArray<ObjectType> *)subarrayWithRange:(NSRange)range;
- (NSString *)componentsJoinedByString:(NSString *)separator;
@end

@interface NSMutableArray<ObjectType> : NSArray<ObjectType>
- (void)addObject:(ObjectType)anObject;
- (void)sortUsingSelector:(SEL)comparator;
@end

@interface NSDictionary<KeyType, ObjectType> : NSObject <NSCopying, NSFastEnumeration> {
@protected
    id *_keys;
    id *_vals;
    NSUInteger _count;
    NSUInteger _cap;
}
@property (readonly) NSUInteger count;
+ (instancetype)dictionary;
+ (instancetype)dictionaryWithObjects:(const ObjectType [])objects forKeys:(const KeyType [])keys count:(NSUInteger)cnt;
- (nullable ObjectType)objectForKey:(KeyType)aKey;
- (nullable ObjectType)objectForKeyedSubscript:(KeyType)key;
@end

@interface NSMutableDictionary<KeyType, ObjectType> : NSDictionary<KeyType, ObjectType>
- (void)setObject:(ObjectType)anObject forKey:(KeyType)aKey;
- (void)setObject:(nullable ObjectType)obj forKeyedSubscript:(KeyType)key;
@end

@interface NSSet<ObjectType> : NSObject <NSCopying, NSFastEnumeration> {
@protected
    NSMutableArray *_arr;
}
+ (instancetype)set;
+ (instancetype)setWithObjects:(ObjectType)firstObj, ...;
- (BOOL)containsObject:(ObjectType)anObject;
@end

@interface NSMutableSet<ObjectType> : NSSet<ObjectType>
- (void)addObject:(ObjectType)object;
@end

@interface NSString : NSObject <NSCopying>
@property (readonly) NSUInteger length;
@property (readonly) const char *UTF8String;
@property (readonly) const char *fileSystemRepresentation;
@property (readonly, copy) NSString *lowercaseString;
@property (readonly, copy) NSString *uppercaseString;
@property (readonly, copy) NSString *lastPathComponent;
@property (readonly, copy) NSString *pathExtension;
@property (readonly, copy) NSString *stringByDeletingLastPathComponent;
@property (readonly, copy) NSString *stringByDeletingPathExtension;
+ (instancetype)stringWithUTF8String:(const char *)nullTerminatedCString;
+ (instancetype)stringWithFormat:(NSString *)format, ...;
- (instancetype)initWithFormat:(NSString *)format arguments:(va_list)argList;
- (instancetype)initWithBytes:(const void *)bytes length:(NSUInteger)len encoding:(NSStringEncoding)encoding;
- (unichar)characterAtIndex:(NSUInteger)index;
- (BOOL)isEqualToString:(NSString *)aString;
- (BOOL)hasPrefix:(NSString *)str;
- (BOOL)hasSuffix:(NSString *)str;
- (NSRange)rangeOfString:(NSString *)searchString;
- (NSComparisonResult)compare:(NSString *)string;
- (NSComparisonResult)compare:(NSString *)string options:(NSStringCompareOptions)mask;
- (NSString *)substringToIndex:(NSUInteger)to;
- (NSString *)substringFromIndex:(NSUInteger)from;
- (NSString *)stringByAppendingString:(NSString *)aString;
- (NSString *)stringByAppendingPathComponent:(NSString *)str;
- (NSString *)stringByReplacingOccurrencesOfString:(NSString *)target withString:(NSString *)replacement;
- (NSString *)stringByTrimmingCharactersInSet:(NSCharacterSet *)set;
- (NSArray<NSString *> *)componentsSeparatedByString:(NSString *)separator;
- (BOOL)writeToFile:(NSString *)path atomically:(BOOL)useAuxiliaryFile encoding:(NSStringEncoding)enc error:(NSError **)error;
@end

@interface MIConstantString : NSString {
    char *c_string;
    unsigned int _const_len;
}
@end

@interface NSMutableString : NSString {
@public
    char *_buf;
    NSUInteger _len;
    NSUInteger _cap;
}
+ (instancetype)string;
- (void)appendString:(NSString *)aString;
- (void)appendFormat:(NSString *)format, ...;
- (void)setString:(NSString *)aString;
- (NSUInteger)replaceOccurrencesOfString:(NSString *)target
                              withString:(NSString *)replacement
                                 options:(NSStringCompareOptions)options
                                   range:(NSRange)searchRange;
@end

@interface NSCharacterSet : NSObject
+ (NSCharacterSet *)whitespaceAndNewlineCharacterSet;
- (BOOL)characterIsMember:(unichar)aCharacter;
@end

@interface NSNumber : NSObject <NSCopying> {
@protected
    int _kind;
    long long _i;
    unsigned long long _u;
    double _d;
}
@property (readonly) int intValue;
@property (readonly) long long longLongValue;
@property (readonly) unsigned long long unsignedLongLongValue;
@property (readonly) double doubleValue;
@property (readonly) BOOL boolValue;
+ (NSNumber *)numberWithChar:(char)value;
+ (NSNumber *)numberWithUnsignedChar:(unsigned char)value;
+ (NSNumber *)numberWithShort:(short)value;
+ (NSNumber *)numberWithUnsignedShort:(unsigned short)value;
+ (NSNumber *)numberWithInt:(int)value;
+ (NSNumber *)numberWithUnsignedInt:(unsigned int)value;
+ (NSNumber *)numberWithLong:(long)value;
+ (NSNumber *)numberWithUnsignedLong:(unsigned long)value;
+ (NSNumber *)numberWithLongLong:(long long)value;
+ (NSNumber *)numberWithUnsignedLongLong:(unsigned long long)value;
+ (NSNumber *)numberWithFloat:(float)value;
+ (NSNumber *)numberWithDouble:(double)value;
+ (NSNumber *)numberWithBool:(BOOL)value;
+ (NSNumber *)numberWithInteger:(NSInteger)value;
+ (NSNumber *)numberWithUnsignedInteger:(NSUInteger)value;
@end

@interface NSData : NSObject <NSCopying> {
@protected
    void *_bytes;
    NSUInteger _length;
}
@property (readonly) const void *bytes;
@property (readonly) NSUInteger length;
+ (instancetype)data;
+ (instancetype)dataWithBytes:(const void *)bytes length:(NSUInteger)length;
+ (nullable instancetype)dataWithContentsOfFile:(NSString *)path options:(NSUInteger)readOptionsMask error:(NSError **)errorPtr;
@end

@interface NSDate : NSObject <NSCopying> {
@protected
    NSTimeInterval _t;
}
@property (readonly) NSTimeInterval timeIntervalSince1970;
+ (instancetype)date;
+ (instancetype)dateWithTimeIntervalSince1970:(NSTimeInterval)secs;
@end

@interface NSError : NSObject <NSCopying> {
@protected
    NSString *_domain;
    NSInteger _code;
    NSDictionary *_userInfo;
}
@property (readonly, copy) NSString *domain;
@property (readonly) NSInteger code;
@property (readonly, copy) NSDictionary *userInfo;
@property (readonly, copy) NSString *localizedDescription;
+ (instancetype)errorWithDomain:(NSString *)domain code:(NSInteger)code userInfo:(nullable NSDictionary *)dict;
@end

extern NSString *const NSLocalizedDescriptionKey;

@interface NSFileManager : NSObject
+ (NSFileManager *)defaultManager;
- (BOOL)fileExistsAtPath:(NSString *)path;
- (BOOL)createDirectoryAtPath:(NSString *)path
  withIntermediateDirectories:(BOOL)createIntermediates
                   attributes:(nullable NSDictionary *)attributes
                        error:(NSError **)error;
- (nullable NSArray<NSString *> *)contentsOfDirectoryAtPath:(NSString *)path error:(NSError **)error;
- (BOOL)removeItemAtPath:(NSString *)path error:(NSError **)error;
@end

@interface NSPropertyListSerialization : NSObject
+ (nullable NSData *)dataWithPropertyList:(id)plist
                                   format:(NSPropertyListFormat)format
                                  options:(NSUInteger)opt
                                    error:(NSError **)error;
+ (nullable id)propertyListWithData:(NSData *)data
                            options:(NSPropertyListMutabilityOptions)opt
                             format:(nullable NSPropertyListFormat *)format
                              error:(NSError **)error;
@end

NSArray<NSString *> *NSSearchPathForDirectoriesInDomains(NSSearchPathDirectory directory, NSSearchPathDomainMask domainMask, BOOL expandTilde);

#endif
