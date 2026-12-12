/*
 * Host-testing Foundation compatibility shim implementation for Linux x86_64.
 */
#define _GNU_SOURCE
#import <Foundation/Foundation.h>
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

// Minimal Apple Blocks runtime support for clang -fobjc-runtime=gcc -fblocks
struct Block_layout {
    void *isa;
    int flags;
    int reserved;
    void (*invoke)(void *, ...);
    struct Block_descriptor {
        unsigned long reserved;
        unsigned long size;
        void (*copy_helper)(void *dst, void *src);
        void (*dispose_helper)(void *src);
    } *descriptor;
};

void *_NSConcreteStackBlock[32] = {0};
void *_NSConcreteGlobalBlock[32] = {0};

void *_Block_copy(const void *aBlock) {
    if (!aBlock) return NULL;
    struct Block_layout *src = (struct Block_layout *)aBlock;
    if (src->flags & (1 << 28)) return (void *)src; // global block
    size_t sz = src->descriptor ? src->descriptor->size : sizeof(struct Block_layout);
    struct Block_layout *dst = (struct Block_layout *)malloc(sz);
    memcpy(dst, src, sz);
    dst->flags |= (1 << 24);
    if ((src->flags & (1 << 25)) && src->descriptor && src->descriptor->copy_helper) {
        src->descriptor->copy_helper(dst, src);
    }
    return dst;
}
void _Block_release(const void *aBlock) { (void)aBlock; }
void _Block_object_assign(void *dst, const void *src, const int flags) {
    (void)flags;
    *(void **)dst = (void *)src;
}
void _Block_object_dispose(const void *src, const int flags) {
    (void)src; (void)flags;
}

void objc_enumerationMutation(id obj) {
    (void)obj;
    fprintf(stderr, "objc_enumerationMutation called!\n");
    abort();
}

NSString *const NSLocalizedDescriptionKey = @"NSLocalizedDescription";

@implementation NSObject
+ (Class)class { return self; }
- (Class)class { return object_getClass(self); }
+ (instancetype)alloc { return (id)class_createInstance(self, 0); }
- (instancetype)init { return self; }
+ (instancetype)new { return [[self alloc] init]; }
- (id)copy { return [self copyWithZone:NULL]; }
- (id)copyWithZone:(void *)zone { (void)zone; return self; }
- (id)mutableCopy { return self; }
- (id)retain { return self; }
- (oneway void)release {}
- (id)autorelease { return self; }
- (void)dealloc {}
- (BOOL)isEqual:(id)object { return self == object; }
- (NSUInteger)hash { return (NSUInteger)(uintptr_t)self; }
- (BOOL)isKindOfClass:(Class)aClass {
    for (Class c = object_getClass(self); c != Nil; c = class_getSuperclass(c)) {
        if (c == aClass) return YES;
    }
    return NO;
}
@end

@implementation NSAutoreleasePool
- (void)drain {}
@end

@implementation NSString

+ (instancetype)stringWithUTF8String:(const char *)cStr {
    if (!cStr) return nil;
    return [[NSMutableString alloc] initWithBytes:cStr length:(NSUInteger)strlen(cStr) encoding:NSUTF8StringEncoding];
}

static NSString *FormatNSString(NSString *fmt, va_list ap) {
    // Expand %@ into %s after converting %@ args sequentially
    const char *f = fmt.UTF8String ?: "";
    NSMutableString *out = [NSMutableString string];
    size_t flen = strlen(f);
    for (size_t i = 0; i < flen; i++) {
        if (f[i] == '%' && i + 1 < flen) {
            if (f[i + 1] == '%') {
                [out appendString:@"%"];
                i++;
                continue;
            }
            // Find conversion specifier
            size_t j = i + 1;
            while (j < flen && (isdigit((unsigned char)f[j]) || f[j] == '-' || f[j] == '+' ||
                                f[j] == ' ' || f[j] == '#' || f[j] == '.' || f[j] == '*' ||
                                f[j] == 'l' || f[j] == 'h' || f[j] == 'z')) {
                j++;
            }
            if (j < flen && f[j] == '@') {
                id obj = va_arg(ap, id);
                if (!obj) {
                    [out appendString:@"(null)"];
                } else if ([obj isKindOfClass:[NSString class]]) {
                    [out appendString:(NSString *)obj];
                } else if ([obj isKindOfClass:[NSNumber class]]) {
                    [out appendString:[NSString stringWithFormat:@"%lld", [(NSNumber *)obj longLongValue]]];
                } else {
                    [out appendString:[NSString stringWithUTF8String:class_getName(object_getClass(obj))]];
                }
                i = j;
                continue;
            }
            if (j < flen) {
                char spec[64];
                size_t slen = j - i + 1;
                if (slen >= sizeof(spec)) slen = sizeof(spec) - 1;
                memcpy(spec, f + i, slen);
                spec[slen] = '\0';

                char rendered[2048];
                char conv = f[j];
                if (conv == 'd' || conv == 'i' || conv == 'u' || conv == 'x' || conv == 'X' || conv == 'o' || conv == 'c') {
                    if (strstr(spec, "ll")) {
                        long long v = va_arg(ap, long long);
                        snprintf(rendered, sizeof(rendered), spec, v);
                    } else if (strchr(spec, 'l')) {
                        long v = va_arg(ap, long);
                        snprintf(rendered, sizeof(rendered), spec, v);
                    } else {
                        int v = va_arg(ap, int);
                        snprintf(rendered, sizeof(rendered), spec, v);
                    }
                } else if (conv == 'f' || conv == 'g' || conv == 'e' || conv == 'F') {
                    double v = va_arg(ap, double);
                    snprintf(rendered, sizeof(rendered), spec, v);
                } else if (conv == 's') {
                    const char *v = va_arg(ap, const char *);
                    snprintf(rendered, sizeof(rendered), spec, v ?: "(null)");
                } else if (conv == 'p') {
                    void *v = va_arg(ap, void *);
                    snprintf(rendered, sizeof(rendered), spec, v);
                } else {
                    snprintf(rendered, sizeof(rendered), "%s", spec);
                }
                [out appendString:[NSString stringWithUTF8String:rendered]];
                i = j;
                continue;
            }
        }
        char ch[2] = { f[i], '\0' };
        [out appendString:[NSString stringWithUTF8String:ch]];
    }
    return [out copy];
}

+ (instancetype)stringWithFormat:(NSString *)format, ... {
    va_list ap;
    va_start(ap, format);
    NSString *s = FormatNSString(format, ap);
    va_end(ap);
    return s;
}

- (instancetype)initWithFormat:(NSString *)format arguments:(va_list)argList {
    return FormatNSString(format, argList);
}

- (instancetype)initWithBytes:(const void *)bytes length:(NSUInteger)len encoding:(NSStringEncoding)encoding {
    (void)encoding;
    NSMutableString *ms = [[NSMutableString alloc] init];
    ms->_buf = (char *)malloc(len + 1);
    if (bytes && len > 0) memcpy(ms->_buf, bytes, len);
    ms->_buf[len] = '\0';
    ms->_len = len;
    ms->_cap = len + 1;
    return ms;
}

- (const char *)UTF8String { return ""; }
- (const char *)fileSystemRepresentation { return [self UTF8String]; }
- (NSUInteger)length { return 0; }
- (id)copyWithZone:(void *)zone { (void)zone; return [NSString stringWithUTF8String:[self UTF8String]]; }
- (id)mutableCopy {
    NSMutableString *ms = [NSMutableString string];
    [ms setString:self];
    return ms;
}

- (unichar)characterAtIndex:(NSUInteger)index {
    const char *s = [self UTF8String];
    if (index >= strlen(s)) return 0;
    return (unichar)(unsigned char)s[index];
}

- (BOOL)isEqual:(id)object {
    if (self == object) return YES;
    if (![object isKindOfClass:[NSString class]]) return NO;
    return [self isEqualToString:(NSString *)object];
}

- (NSUInteger)hash {
    const char *s = [self UTF8String];
    NSUInteger h = 5381;
    while (*s) h = ((h << 5) + h) + (unsigned char)(*s++);
    return h;
}

- (BOOL)isEqualToString:(NSString *)aString {
    if (!aString) return NO;
    return strcmp([self UTF8String], [aString UTF8String]) == 0;
}

- (BOOL)hasPrefix:(NSString *)str {
    if (!str) return NO;
    const char *a = [self UTF8String], *b = [str UTF8String];
    return strncmp(a, b, strlen(b)) == 0;
}

- (BOOL)hasSuffix:(NSString *)str {
    if (!str) return NO;
    const char *a = [self UTF8String], *b = [str UTF8String];
    size_t la = strlen(a), lb = strlen(b);
    if (lb > la) return NO;
    return strcmp(a + la - lb, b) == 0;
}

- (NSRange)rangeOfString:(NSString *)searchString {
    if (!searchString || !searchString.length) return NSMakeRange(NSNotFound, 0);
    const char *a = [self UTF8String], *b = [searchString UTF8String];
    const char *hit = strstr(a, b);
    if (!hit) return NSMakeRange(NSNotFound, 0);
    return NSMakeRange((NSUInteger)(hit - a), (NSUInteger)strlen(b));
}

- (NSComparisonResult)compare:(NSString *)string {
    return [self compare:string options:0];
}

- (NSComparisonResult)compare:(NSString *)string options:(NSStringCompareOptions)mask {
    const char *a = [self UTF8String], *b = string ? [string UTF8String] : "";
    int r = (mask & NSCaseInsensitiveSearch) ? strcasecmp(a, b) : strcmp(a, b);
    if (r < 0) return NSOrderedAscending;
    if (r > 0) return NSOrderedDescending;
    return NSOrderedSame;
}

- (NSString *)lowercaseString {
    const char *s = [self UTF8String];
    size_t l = strlen(s);
    char *tmp = (char *)malloc(l + 1);
    for (size_t i = 0; i <= l; i++) tmp[i] = (char)tolower((unsigned char)s[i]);
    NSString *res = [NSString stringWithUTF8String:tmp];
    free(tmp);
    return res;
}

- (NSString *)uppercaseString {
    const char *s = [self UTF8String];
    size_t l = strlen(s);
    char *tmp = (char *)malloc(l + 1);
    for (size_t i = 0; i <= l; i++) tmp[i] = (char)toupper((unsigned char)s[i]);
    NSString *res = [NSString stringWithUTF8String:tmp];
    free(tmp);
    return res;
}

- (NSString *)substringToIndex:(NSUInteger)to {
    const char *s = [self UTF8String];
    size_t l = strlen(s);
    if (to > l) to = (NSUInteger)l;
    char *tmp = (char *)malloc(to + 1);
    memcpy(tmp, s, to);
    tmp[to] = '\0';
    NSString *res = [NSString stringWithUTF8String:tmp];
    free(tmp);
    return res;
}

- (NSString *)substringFromIndex:(NSUInteger)from {
    const char *s = [self UTF8String];
    size_t l = strlen(s);
    if (from >= l) return @"";
    return [NSString stringWithUTF8String:s + from];
}

- (NSString *)stringByAppendingString:(NSString *)aString {
    const char *a = [self UTF8String], *b = aString ? [aString UTF8String] : "";
    size_t la = strlen(a), lb = strlen(b);
    char *tmp = (char *)malloc(la + lb + 1);
    memcpy(tmp, a, la);
    memcpy(tmp + la, b, lb + 1);
    NSString *res = [NSString stringWithUTF8String:tmp];
    free(tmp);
    return res;
}

- (NSString *)stringByAppendingPathComponent:(NSString *)str {
    if (!str.length) return self;
    const char *a = [self UTF8String], *b = [str UTF8String];
    size_t la = strlen(a);
    while (*b == '/') b++;
    if (la == 0) return [NSString stringWithUTF8String:b];
    if (a[la - 1] == '/') return [self stringByAppendingString:[NSString stringWithUTF8String:b]];
    return [[self stringByAppendingString:@"/"] stringByAppendingString:[NSString stringWithUTF8String:b]];
}

- (NSString *)lastPathComponent {
    const char *s = [self UTF8String];
    size_t l = strlen(s);
    while (l > 1 && s[l - 1] == '/') l--;
    const char *slash = NULL;
    for (size_t i = l; i > 0; i--) {
        if (s[i - 1] == '/') { slash = s + i - 1; break; }
    }
    if (!slash) return [self substringToIndex:(NSUInteger)l];
    return [[NSString stringWithUTF8String:slash + 1] substringToIndex:(NSUInteger)(s + l - (slash + 1))];
}

- (NSString *)stringByDeletingLastPathComponent {
    const char *s = [self UTF8String];
    size_t l = strlen(s);
    while (l > 1 && s[l - 1] == '/') l--;
    const char *slash = NULL;
    for (size_t i = l; i > 0; i--) {
        if (s[i - 1] == '/') { slash = s + i - 1; break; }
    }
    if (!slash) return @"";
    if (slash == s) return @"/";
    return [self substringToIndex:(NSUInteger)(slash - s)];
}

- (NSString *)pathExtension {
    NSString *last = [self lastPathComponent];
    const char *s = [last UTF8String];
    const char *dot = strrchr(s, '.');
    if (!dot || dot == s) return @"";
    return [NSString stringWithUTF8String:dot + 1];
}

- (NSString *)stringByDeletingPathExtension {
    const char *s = [self UTF8String];
    const char *slash = strrchr(s, '/');
    const char *dot = strrchr(s, '.');
    if (!dot || (slash && dot < slash) || dot == s || (slash && dot == slash + 1)) return self;
    return [self substringToIndex:(NSUInteger)(dot - s)];
}

- (NSString *)stringByReplacingOccurrencesOfString:(NSString *)target withString:(NSString *)replacement {
    NSMutableString *ms = [self mutableCopy];
    [ms replaceOccurrencesOfString:target withString:replacement options:0 range:NSMakeRange(0, ms.length)];
    return [ms copy];
}

- (NSString *)stringByTrimmingCharactersInSet:(NSCharacterSet *)set {
    const char *s = [self UTF8String];
    size_t l = strlen(s);
    size_t start = 0;
    while (start < l && [set characterIsMember:(unichar)(unsigned char)s[start]]) start++;
    size_t end = l;
    while (end > start && [set characterIsMember:(unichar)(unsigned char)s[end - 1]]) end--;
    char *tmp = (char *)malloc(end - start + 1);
    memcpy(tmp, s + start, end - start);
    tmp[end - start] = '\0';
    NSString *res = [NSString stringWithUTF8String:tmp];
    free(tmp);
    return res;
}

- (NSArray<NSString *> *)componentsSeparatedByString:(NSString *)separator {
    NSMutableArray *arr = [NSMutableArray array];
    const char *s = [self UTF8String];
    const char *sep = separator ? [separator UTF8String] : "";
    size_t sepLen = strlen(sep);
    if (sepLen == 0) {
        [arr addObject:self];
        return [arr copy];
    }
    const char *cur = s;
    for (;;) {
        const char *hit = strstr(cur, sep);
        if (!hit) {
            [arr addObject:[NSString stringWithUTF8String:cur]];
            break;
        }
        size_t chunkLen = (size_t)(hit - cur);
        char *tmp = (char *)malloc(chunkLen + 1);
        memcpy(tmp, cur, chunkLen);
        tmp[chunkLen] = '\0';
        [arr addObject:[NSString stringWithUTF8String:tmp]];
        free(tmp);
        cur = hit + sepLen;
    }
    return [arr copy];
}

- (BOOL)writeToFile:(NSString *)path atomically:(BOOL)useAuxiliaryFile encoding:(NSStringEncoding)enc error:(NSError **)error {
    (void)useAuxiliaryFile; (void)enc;
    const char *p = path.fileSystemRepresentation;
    const char *u = [self UTF8String];
    FILE *fp = fopen(p, "wb");
    if (!fp) {
        if (error) *error = [NSError errorWithDomain:@"NSPOSIXErrorDomain" code:errno userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithUTF8String:strerror(errno)] }];
        return NO;
    }
    size_t len = strlen(u);
    size_t w = fwrite(u, 1, len, fp);
    fclose(fp);
    if (w != len) {
        if (error) *error = [NSError errorWithDomain:@"NSPOSIXErrorDomain" code:EIO userInfo:@{ NSLocalizedDescriptionKey: @"short write" }];
        return NO;
    }
    return YES;
}
@end

@implementation MIConstantString
- (const char *)UTF8String { return c_string ?: ""; }
- (NSUInteger)length { return _const_len; }
@end

@implementation NSMutableString
+ (instancetype)string {
    NSMutableString *ms = [[self alloc] init];
    ms->_cap = 64;
    ms->_buf = (char *)calloc(1, 64);
    ms->_len = 0;
    return ms;
}
- (const char *)UTF8String { return _buf ?: ""; }
- (NSUInteger)length { return _len; }
- (void)ensureCap:(NSUInteger)needed {
    if (needed + 1 <= _cap) return;
    NSUInteger ncap = _cap ? _cap : 64;
    while (ncap < needed + 1) ncap *= 2;
    _buf = (char *)realloc(_buf, ncap);
    _cap = ncap;
}
- (void)appendString:(NSString *)aString {
    if (!aString) return;
    const char *add = [aString UTF8String];
    size_t alen = strlen(add);
    [self ensureCap:_len + (NSUInteger)alen];
    memcpy(_buf + _len, add, alen + 1);
    _len += (NSUInteger)alen;
}
- (void)appendFormat:(NSString *)format, ... {
    va_list ap;
    va_start(ap, format);
    NSString *s = FormatNSString(format, ap);
    va_end(ap);
    [self appendString:s];
}
- (void)setString:(NSString *)aString {
    if (!_buf) { _cap = 64; _buf = (char *)calloc(1, 64); }
    _len = 0;
    _buf[0] = '\0';
    [self appendString:aString];
}
- (NSUInteger)replaceOccurrencesOfString:(NSString *)target withString:(NSString *)replacement options:(NSStringCompareOptions)options range:(NSRange)searchRange {
    (void)searchRange;
    if (!target.length) return 0;
    const char *src = [self UTF8String];
    const char *t = [target UTF8String];
    const char *r = replacement ? [replacement UTF8String] : "";
    size_t tlen = strlen(t), rlen = strlen(r);
    NSMutableString *out = [NSMutableString string];
    NSUInteger count = 0;
    const char *p = src;
    while (*p) {
        BOOL match = ((options & NSCaseInsensitiveSearch) ? strncasecmp(p, t, tlen) == 0 : strncmp(p, t, tlen) == 0);
        if (match) {
            [out appendString:[NSString stringWithUTF8String:r]];
            p += tlen;
            count++;
        } else {
            char c[2] = { *p, '\0' };
            [out appendString:[NSString stringWithUTF8String:c]];
            p++;
        }
    }
    (void)rlen;
    [self setString:out];
    return count;
}
@end

@implementation NSCharacterSet
+ (NSCharacterSet *)whitespaceAndNewlineCharacterSet { return [[self alloc] init]; }
- (BOOL)characterIsMember:(unichar)aCharacter {
    return (aCharacter == ' ' || aCharacter == '\t' || aCharacter == '\n' || aCharacter == '\r');
}
@end

@implementation NSNumber
+ (NSNumber *)numberWithChar:(char)v { return [self numberWithLongLong:v]; }
+ (NSNumber *)numberWithUnsignedChar:(unsigned char)v { return [self numberWithUnsignedLongLong:v]; }
+ (NSNumber *)numberWithShort:(short)v { return [self numberWithLongLong:v]; }
+ (NSNumber *)numberWithUnsignedShort:(unsigned short)v { return [self numberWithUnsignedLongLong:v]; }
+ (NSNumber *)numberWithInt:(int)v { return [self numberWithLongLong:v]; }
+ (NSNumber *)numberWithUnsignedInt:(unsigned int)v { return [self numberWithUnsignedLongLong:v]; }
+ (NSNumber *)numberWithLong:(long)v { return [self numberWithLongLong:v]; }
+ (NSNumber *)numberWithUnsignedLong:(unsigned long)v { return [self numberWithUnsignedLongLong:v]; }
+ (NSNumber *)numberWithInteger:(NSInteger)v { return [self numberWithLongLong:v]; }
+ (NSNumber *)numberWithUnsignedInteger:(NSUInteger)v { return [self numberWithUnsignedLongLong:v]; }
+ (NSNumber *)numberWithBool:(BOOL)v { return [self numberWithLongLong:(v ? 1 : 0)]; }
+ (NSNumber *)numberWithFloat:(float)v { return [self numberWithDouble:(double)v]; }
+ (NSNumber *)numberWithLongLong:(long long)v {
    NSNumber *n = [[self alloc] init];
    n->_kind = 0; n->_i = v; n->_u = (unsigned long long)v; n->_d = (double)v;
    return n;
}
+ (NSNumber *)numberWithUnsignedLongLong:(unsigned long long)v {
    NSNumber *n = [[self alloc] init];
    n->_kind = 1; n->_u = v; n->_i = (long long)v; n->_d = (double)v;
    return n;
}
+ (NSNumber *)numberWithDouble:(double)v {
    NSNumber *n = [[self alloc] init];
    n->_kind = 2; n->_d = v; n->_i = (long long)v; n->_u = (unsigned long long)v;
    return n;
}
- (int)intValue { return (int)_i; }
- (long long)longLongValue { return _i; }
- (unsigned long long)unsignedLongLongValue { return _u; }
- (double)doubleValue { return _d; }
- (BOOL)boolValue { return _i != 0 || _u != 0 || _d != 0.0; }
- (id)copyWithZone:(void *)zone { (void)zone; return self; }
- (BOOL)isEqual:(id)object {
    if (self == object) return YES;
    if (![object isKindOfClass:[NSNumber class]]) return NO;
    NSNumber *o = (NSNumber *)object;
    if (_kind == 2 || o->_kind == 2) return _d == o->_d;
    return _i == o->_i && _u == o->_u;
}
- (NSUInteger)hash { return (NSUInteger)_u; }
@end

@implementation NSArray
+ (instancetype)array { return [[self alloc] init]; }
+ (instancetype)arrayWithObject:(id)anObject {
    return [self arrayWithObjects:&anObject count:1];
}
+ (instancetype)arrayWithObjects:(const id [])objects count:(NSUInteger)cnt {
    NSArray *a = [[self alloc] init];
    a->_count = cnt;
    a->_cap = cnt > 0 ? cnt : 1;
    a->_items = (id *)calloc(a->_cap, sizeof(id));
    for (NSUInteger i = 0; i < cnt; i++) a->_items[i] = objects[i];
    return a;
}
- (NSUInteger)count { return _count; }
- (id)firstObject { return _count ? _items[0] : nil; }
- (id)lastObject { return _count ? _items[_count - 1] : nil; }
- (id)objectAtIndex:(NSUInteger)index {
    if (index >= _count) { fprintf(stderr, "NSArray OOB\n"); abort(); }
    return _items[index];
}
- (id)objectAtIndexedSubscript:(NSUInteger)idx { return [self objectAtIndex:idx]; }
- (BOOL)containsObject:(id)anObject {
    for (NSUInteger i = 0; i < _count; i++) {
        if ([_items[i] isEqual:anObject]) return YES;
    }
    return NO;
}
- (id)copyWithZone:(void *)zone { (void)zone; return [NSArray arrayWithObjects:_items count:_count]; }
- (id)mutableCopy {
    NSMutableArray *ma = [NSMutableArray array];
    for (NSUInteger i = 0; i < _count; i++) [ma addObject:_items[i]];
    return ma;
}
- (NSArray *)subarrayWithRange:(NSRange)range {
    return [NSArray arrayWithObjects:_items + range.location count:range.length];
}
- (NSString *)componentsJoinedByString:(NSString *)separator {
    NSMutableString *ms = [NSMutableString string];
    for (NSUInteger i = 0; i < _count; i++) {
        if (i > 0 && separator) [ms appendString:separator];
        [ms appendFormat:@"%@", _items[i]];
    }
    return [ms copy];
}
- (NSUInteger)countByEnumeratingWithState:(NSFastEnumerationState *)state
                                  objects:(id __unsafe_unretained [])buffer
                                    count:(NSUInteger)len {
    (void)buffer; (void)len;
    static unsigned long dummyMut = 0;
    if (state->state != 0) return 0;
    state->state = 1;
    state->itemsPtr = _items;
    state->mutationsPtr = &dummyMut;
    return _count;
}
@end

@implementation NSMutableArray
- (void)addObject:(id)anObject {
    if (!anObject) return;
    if (_count >= _cap) {
        _cap = _cap ? _cap * 2 : 8;
        _items = (id *)realloc(_items, _cap * sizeof(id));
    }
    _items[_count++] = anObject;
}
- (void)sortUsingSelector:(SEL)comparator {
    for (NSUInteger i = 0; i < _count; i++) {
        for (NSUInteger j = i + 1; j < _count; j++) {
            typedef NSComparisonResult (*CmpFn)(id, SEL, id);
            IMP imp = class_getMethodImplementation(object_getClass(_items[i]), comparator);
            CmpFn fn = (CmpFn)(void *)imp;
            if (fn && fn(_items[i], comparator, _items[j]) == NSOrderedDescending) {
                id tmp = _items[i]; _items[i] = _items[j]; _items[j] = tmp;
            }
        }
    }
}
@end

@implementation NSDictionary
+ (instancetype)dictionary { return [[self alloc] init]; }
+ (instancetype)dictionaryWithObjects:(const id [])objects forKeys:(const id [])keys count:(NSUInteger)cnt {
    NSDictionary *d = [[self alloc] init];
    d->_count = cnt;
    d->_cap = cnt > 0 ? cnt : 1;
    d->_keys = (id *)calloc(d->_cap, sizeof(id));
    d->_vals = (id *)calloc(d->_cap, sizeof(id));
    for (NSUInteger i = 0; i < cnt; i++) { d->_keys[i] = keys[i]; d->_vals[i] = objects[i]; }
    return d;
}
- (NSUInteger)count { return _count; }
- (id)objectForKey:(id)aKey {
    if (!aKey) return nil;
    for (NSUInteger i = 0; i < _count; i++) {
        if ([_keys[i] isEqual:aKey]) return _vals[i];
    }
    return nil;
}
- (id)objectForKeyedSubscript:(id)key { return [self objectForKey:key]; }
- (id)copyWithZone:(void *)zone { (void)zone; return [NSDictionary dictionaryWithObjects:_vals forKeys:_keys count:_count]; }
- (id)mutableCopy {
    NSMutableDictionary *md = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < _count; i++) [md setObject:_vals[i] forKey:_keys[i]];
    return md;
}
- (NSUInteger)countByEnumeratingWithState:(NSFastEnumerationState *)state
                                  objects:(id __unsafe_unretained [])buffer
                                    count:(NSUInteger)len {
    (void)buffer; (void)len;
    static unsigned long dummyMut = 0;
    if (state->state != 0) return 0;
    state->state = 1;
    state->itemsPtr = _keys;
    state->mutationsPtr = &dummyMut;
    return _count;
}
@end

@implementation NSMutableDictionary
- (void)setObject:(id)anObject forKey:(id)aKey {
    if (!aKey || !anObject) return;
    for (NSUInteger i = 0; i < _count; i++) {
        if ([_keys[i] isEqual:aKey]) { _vals[i] = anObject; return; }
    }
    if (_count >= _cap) {
        _cap = _cap ? _cap * 2 : 8;
        _keys = (id *)realloc(_keys, _cap * sizeof(id));
        _vals = (id *)realloc(_vals, _cap * sizeof(id));
    }
    _keys[_count] = aKey;
    _vals[_count] = anObject;
    _count++;
}
- (void)setObject:(id)obj forKeyedSubscript:(id)key {
    if (obj) [self setObject:obj forKey:key];
}
@end

@implementation NSSet
+ (instancetype)set {
    NSSet *s = [[self alloc] init];
    s->_arr = [NSMutableArray array];
    return s;
}
+ (instancetype)setWithObjects:(id)firstObj, ... {
    NSSet *s = [self set];
    va_list ap;
    va_start(ap, firstObj);
    for (id obj = firstObj; obj != nil; obj = va_arg(ap, id)) {
        if (![s containsObject:obj]) [s->_arr addObject:obj];
    }
    va_end(ap);
    return s;
}
- (id)copyWithZone:(void *)zone { (void)zone; return self; }
- (BOOL)containsObject:(id)anObject {
    for (NSUInteger i = 0; i < [_arr count]; i++) {
        if ([[_arr objectAtIndex:i] isEqual:anObject]) return YES;
    }
    return NO;
}
- (NSUInteger)countByEnumeratingWithState:(NSFastEnumerationState *)state
                                  objects:(id __unsafe_unretained [])buffer
                                    count:(NSUInteger)len {
    return [_arr countByEnumeratingWithState:state objects:buffer count:len];
}
@end

@implementation NSMutableSet
- (void)addObject:(id)object {
    if (object && ![self containsObject:object]) [_arr addObject:object];
}
@end

@implementation NSData
+ (instancetype)data { return [[self alloc] init]; }
+ (instancetype)dataWithBytes:(const void *)bytes length:(NSUInteger)length {
    NSData *d = [[self alloc] init];
    if (length > 0 && bytes) {
        d->_bytes = malloc(length);
        memcpy(d->_bytes, bytes, length);
        d->_length = length;
    }
    return d;
}
+ (instancetype)dataWithContentsOfFile:(NSString *)path options:(NSUInteger)opts error:(NSError **)error {
    (void)opts;
    FILE *fp = fopen(path.fileSystemRepresentation, "rb");
    if (!fp) {
        if (error) *error = [NSError errorWithDomain:@"NSPOSIXErrorDomain" code:errno userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithUTF8String:strerror(errno)] }];
        return nil;
    }
    fseek(fp, 0, SEEK_END);
    long sz = ftell(fp);
    fseek(fp, 0, SEEK_SET);
    void *buf = malloc((size_t)(sz > 0 ? sz : 1));
    size_t got = sz > 0 ? fread(buf, 1, (size_t)sz, fp) : 0;
    fclose(fp);
    NSData *d = [NSData dataWithBytes:buf length:(NSUInteger)got];
    free(buf);
    return d;
}
- (id)copyWithZone:(void *)zone { (void)zone; return self; }
- (const void *)bytes { return _bytes; }
- (NSUInteger)length { return _length; }
@end

@implementation NSDate
+ (instancetype)date {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return [self dateWithTimeIntervalSince1970:(double)tv.tv_sec + (double)tv.tv_usec / 1e6];
}
+ (instancetype)dateWithTimeIntervalSince1970:(NSTimeInterval)secs {
    NSDate *d = [[self alloc] init];
    d->_t = secs;
    return d;
}
- (id)copyWithZone:(void *)zone { (void)zone; return self; }
- (NSTimeInterval)timeIntervalSince1970 { return _t; }
@end

@implementation NSError
+ (instancetype)errorWithDomain:(NSString *)domain code:(NSInteger)code userInfo:(NSDictionary *)dict {
    NSError *e = [[self alloc] init];
    e->_domain = domain ?: @"";
    e->_code = code;
    e->_userInfo = dict ?: @{};
    return e;
}
- (NSString *)domain { return _domain; }
- (NSInteger)code { return _code; }
- (NSDictionary *)userInfo { return _userInfo; }
- (id)copyWithZone:(void *)zone { (void)zone; return self; }
- (NSString *)localizedDescription {
    return [_userInfo objectForKey:NSLocalizedDescriptionKey] ?: [NSString stringWithFormat:@"%@ (%ld)", _domain, (long)_code];
}
@end

@implementation NSFileManager
+ (NSFileManager *)defaultManager { return [[self alloc] init]; }
- (BOOL)fileExistsAtPath:(NSString *)path {
    struct stat st;
    return path.length && lstat(path.fileSystemRepresentation, &st) == 0;
}
- (BOOL)createDirectoryAtPath:(NSString *)path withIntermediateDirectories:(BOOL)createIntermediates attributes:(NSDictionary *)attributes error:(NSError **)error {
    (void)attributes;
    if (!path.length) return NO;
    const char *p = path.fileSystemRepresentation;
    if (!createIntermediates) {
        if (mkdir(p, 0755) == 0 || errno == EEXIST) return YES;
        if (error) *error = [NSError errorWithDomain:@"NSPOSIXErrorDomain" code:errno userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithUTF8String:strerror(errno)] }];
        return NO;
    }
    char *tmp = strdup(p);
    size_t len = strlen(tmp);
    if (len > 1 && tmp[len - 1] == '/') tmp[len - 1] = '\0';
    for (char *q = tmp + 1; *q; q++) {
        if (*q == '/') {
            *q = '\0';
            if (mkdir(tmp, 0755) != 0 && errno != EEXIST) {
                int e = errno; free(tmp);
                if (error) *error = [NSError errorWithDomain:@"NSPOSIXErrorDomain" code:e userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithUTF8String:strerror(e)] }];
                return NO;
            }
            *q = '/';
        }
    }
    if (mkdir(tmp, 0755) != 0 && errno != EEXIST) {
        int e = errno; free(tmp);
        if (error) *error = [NSError errorWithDomain:@"NSPOSIXErrorDomain" code:e userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithUTF8String:strerror(e)] }];
        return NO;
    }
    free(tmp);
    return YES;
}
- (NSArray<NSString *> *)contentsOfDirectoryAtPath:(NSString *)path error:(NSError **)error {
    DIR *d = opendir(path.fileSystemRepresentation);
    if (!d) {
        if (error) *error = [NSError errorWithDomain:@"NSPOSIXErrorDomain" code:errno userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithUTF8String:strerror(errno)] }];
        return nil;
    }
    NSMutableArray *arr = [NSMutableArray array];
    struct dirent *e;
    while ((e = readdir(d)) != NULL) {
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
        [arr addObject:[NSString stringWithUTF8String:e->d_name]];
    }
    closedir(d);
    return [arr copy];
}
- (BOOL)removeItemAtPath:(NSString *)path error:(NSError **)error {
    const char *p = path.fileSystemRepresentation;
    struct stat st;
    if (lstat(p, &st) != 0) {
        if (errno == ENOENT) return YES;
        if (error) *error = [NSError errorWithDomain:@"NSPOSIXErrorDomain" code:errno userInfo:nil];
        return NO;
    }
    if (S_ISDIR(st.st_mode)) {
        NSArray *children = [self contentsOfDirectoryAtPath:path error:nil];
        for (NSString *c in children) {
            [self removeItemAtPath:[path stringByAppendingPathComponent:c] error:nil];
        }
        return rmdir(p) == 0;
    }
    return unlink(p) == 0;
}
@end

// Simple XML Plist writer/reader for HostFoundation
static void AppendXMLEscaped(NSMutableString *out, NSString *s) {
    NSString *e = [s stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"];
    e = [e stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"];
    e = [e stringByReplacingOccurrencesOfString:@">" withString:@"&gt;"];
    [out appendString:e];
}
static void WritePlistNode(NSMutableString *out, id obj) {
    if ([obj isKindOfClass:[NSDictionary class]]) {
        [out appendString:@"<dict>\n"];
        NSDictionary *d = (NSDictionary *)obj;
        for (NSString *k in d) {
            [out appendString:@"<key>"]; AppendXMLEscaped(out, k); [out appendString:@"</key>\n"];
            WritePlistNode(out, [d objectForKey:k]);
        }
        [out appendString:@"</dict>\n"];
    } else if ([obj isKindOfClass:[NSArray class]]) {
        [out appendString:@"<array>\n"];
        for (id item in (NSArray *)obj) WritePlistNode(out, item);
        [out appendString:@"</array>\n"];
    } else if ([obj isKindOfClass:[NSString class]]) {
        [out appendString:@"<string>"]; AppendXMLEscaped(out, (NSString *)obj); [out appendString:@"</string>\n"];
    } else if ([obj isKindOfClass:[NSNumber class]]) {
        [out appendFormat:@"<integer>%lld</integer>\n", [(NSNumber *)obj longLongValue]];
    } else if ([obj isKindOfClass:[NSDate class]]) {
        time_t t = (time_t)[(NSDate *)obj timeIntervalSince1970];
        struct tm tm_utc;
        gmtime_r(&t, &tm_utc);
        char b[40];
        strftime(b, sizeof(b), "%Y-%m-%dT%H:%M:%SZ", &tm_utc);
        [out appendFormat:@"<date>%s</date>\n", b];
    }
}

static void SkipWS(const char **p) {
    while (**p && isspace((unsigned char)**p)) (*p)++;
}
static NSString *ReadTagContent(const char **p, const char *closeTag) {
    const char *end = strstr(*p, closeTag);
    if (!end) return @"";
    size_t len = (size_t)(end - *p);
    char *tmp = (char *)malloc(len + 1);
    memcpy(tmp, *p, len);
    tmp[len] = '\0';
    *p = end + strlen(closeTag);
    NSString *s = [NSString stringWithUTF8String:tmp];
    free(tmp);
    s = [s stringByReplacingOccurrencesOfString:@"&lt;" withString:@"<"];
    s = [s stringByReplacingOccurrencesOfString:@"&gt;" withString:@">"];
    s = [s stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"];
    return s;
}
static id ParsePlistNode(const char **p) {
    SkipWS(p);
    if (strncmp(*p, "<dict>", 6) == 0) {
        *p += 6;
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        for (;;) {
            SkipWS(p);
            if (strncmp(*p, "</dict>", 7) == 0) { *p += 7; break; }
            if (strncmp(*p, "<key>", 5) != 0) break;
            *p += 5;
            NSString *k = ReadTagContent(p, "</key>");
            id v = ParsePlistNode(p);
            if (k && v) [d setObject:v forKey:k];
        }
        return [d copy];
    } else if (strncmp(*p, "<array>", 7) == 0) {
        *p += 7;
        NSMutableArray *a = [NSMutableArray array];
        for (;;) {
            SkipWS(p);
            if (strncmp(*p, "</array>", 8) == 0) { *p += 8; break; }
            id v = ParsePlistNode(p);
            if (!v) break;
            [a addObject:v];
        }
        return [a copy];
    } else if (strncmp(*p, "<string>", 8) == 0) {
        *p += 8;
        return ReadTagContent(p, "</string>");
    } else if (strncmp(*p, "<integer>", 9) == 0) {
        *p += 9;
        NSString *s = ReadTagContent(p, "</integer>");
        return [NSNumber numberWithLongLong:strtoll(s.UTF8String, NULL, 10)];
    } else if (strncmp(*p, "<true/>", 7) == 0) {
        *p += 7;
        return [NSNumber numberWithBool:YES];
    } else if (strncmp(*p, "<false/>", 8) == 0) {
        *p += 8;
        return [NSNumber numberWithBool:NO];
    } else if (strncmp(*p, "<real>", 6) == 0) {
        *p += 6;
        NSString *s = ReadTagContent(p, "</real>");
        return [NSNumber numberWithDouble:strtod(s.UTF8String, NULL)];
    } else if (strncmp(*p, "<data>", 6) == 0) {
        *p += 6;
        (void)ReadTagContent(p, "</data>");
        return [NSData data];
    } else if (strncmp(*p, "<date>", 6) == 0) {
        *p += 6;
        NSString *s = ReadTagContent(p, "</date>");
        int yr = 0, mo = 0, dy = 0, hr = 0, mn = 0, sc = 0;
        if (sscanf(s.UTF8String, "%d-%d-%dT%d:%d:%d", &yr, &mo, &dy, &hr, &mn, &sc) == 6) {
            struct tm tm_utc;
            memset(&tm_utc, 0, sizeof(tm_utc));
            tm_utc.tm_year = yr - 1900;
            tm_utc.tm_mon = mo - 1;
            tm_utc.tm_mday = dy;
            tm_utc.tm_hour = hr;
            tm_utc.tm_min = mn;
            tm_utc.tm_sec = sc;
            return [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)timegm(&tm_utc)];
        }
        return [NSDate date];
    }
    return nil;
}

@implementation NSPropertyListSerialization
+ (NSData *)dataWithPropertyList:(id)plist format:(NSPropertyListFormat)format options:(NSUInteger)opt error:(NSError **)error {
    (void)format; (void)opt; (void)error;
    NSMutableString *out = [NSMutableString string];
    [out appendString:@"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"];
    [out appendString:@"<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"];
    [out appendString:@"<plist version=\"1.0\">\n"];
    WritePlistNode(out, plist);
    [out appendString:@"</plist>\n"];
    return [NSData dataWithBytes:out.UTF8String length:strlen(out.UTF8String)];
}
+ (id)propertyListWithData:(NSData *)data options:(NSPropertyListMutabilityOptions)opt format:(NSPropertyListFormat *)format error:(NSError **)error {
    (void)opt; (void)format; (void)error;
    char *buf = (char *)malloc(data.length + 1);
    memcpy(buf, data.bytes, data.length);
    buf[data.length] = '\0';
    const char *p = strstr(buf, "<plist");
    if (p) {
        const char *gt = strchr(p, '>');
        if (gt) p = gt + 1;
    } else {
        p = buf;
    }
    id res = ParsePlistNode(&p);
    free(buf);
    return res;
}
@end

NSArray<NSString *> *NSSearchPathForDirectoriesInDomains(NSSearchPathDirectory directory, NSSearchPathDomainMask domainMask, BOOL expandTilde) {
    (void)directory; (void)domainMask; (void)expandTilde;
    return @[ @"/tmp/mi-host-docs" ];
}
