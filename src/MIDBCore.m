/*
 * MusicImporter - Runtime-adaptive MediaLibrary SQLite DB core (Foundation + sqlite3 only)
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import "MIDBCore.h"
#import <sqlite3.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static NSString *const kMIDBErrorDomain = @"com.katuneko.musicimporter.db";

#pragma mark - Internal value & schema models

@interface MIDBValue : NSObject {
    int _storageType;
    int64_t _intVal;
    double _doubleVal;
    NSString *_textVal;
    NSData *_blobVal;
}
@property (nonatomic, assign) int storageType; // SQLITE_INTEGER, SQLITE_FLOAT, SQLITE_TEXT, SQLITE_BLOB, SQLITE_NULL
@property (nonatomic, assign) int64_t intVal;
@property (nonatomic, assign) double doubleVal;
@property (nonatomic, copy, nullable) NSString *textVal;
@property (nonatomic, strong, nullable) NSData *blobVal;

+ (instancetype)nullValue;
+ (instancetype)intValue:(int64_t)v;
+ (instancetype)doubleValue:(double)v;
+ (instancetype)textValue:(NSString *)v;
+ (instancetype)blobValue:(NSData *)v;
+ (instancetype)valueFromStatement:(sqlite3_stmt *)stmt column:(int)col;
- (int)bindToStatement:(sqlite3_stmt *)stmt index:(int)idx;
- (double)numericAsDouble;
- (NSString *)debugString;
@end

@implementation MIDBValue
@synthesize storageType = _storageType;
@synthesize intVal = _intVal;
@synthesize doubleVal = _doubleVal;
@synthesize textVal = _textVal;
@synthesize blobVal = _blobVal;

+ (instancetype)nullValue {
    MIDBValue *v = [[MIDBValue alloc] init];
    v.storageType = SQLITE_NULL;
    return v;
}
+ (instancetype)intValue:(int64_t)val {
    MIDBValue *v = [[MIDBValue alloc] init];
    v.storageType = SQLITE_INTEGER;
    v.intVal = val;
    return v;
}
+ (instancetype)doubleValue:(double)val {
    MIDBValue *v = [[MIDBValue alloc] init];
    v.storageType = SQLITE_FLOAT;
    v.doubleVal = val;
    return v;
}
+ (instancetype)textValue:(NSString *)val {
    if (!val) return [self nullValue];
    MIDBValue *v = [[MIDBValue alloc] init];
    v.storageType = SQLITE_TEXT;
    v.textVal = val;
    return v;
}
+ (instancetype)blobValue:(NSData *)val {
    if (!val) return [self nullValue];
    MIDBValue *v = [[MIDBValue alloc] init];
    v.storageType = SQLITE_BLOB;
    v.blobVal = val;
    return v;
}
+ (instancetype)valueFromStatement:(sqlite3_stmt *)stmt column:(int)col {
    int t = sqlite3_column_type(stmt, col);
    switch (t) {
        case SQLITE_INTEGER:
            return [self intValue:sqlite3_column_int64(stmt, col)];
        case SQLITE_FLOAT:
            return [self doubleValue:sqlite3_column_double(stmt, col)];
        case SQLITE_TEXT: {
            const unsigned char *txt = sqlite3_column_text(stmt, col);
            int bytes = sqlite3_column_bytes(stmt, col);
            NSString *s = txt ? [[NSString alloc] initWithBytes:txt length:(NSUInteger)bytes encoding:NSUTF8StringEncoding] : @"";
            return [self textValue:s ?: @""];
        }
        case SQLITE_BLOB: {
            const void *blob = sqlite3_column_blob(stmt, col);
            int bytes = sqlite3_column_bytes(stmt, col);
            NSData *d = (blob && bytes > 0) ? [NSData dataWithBytes:blob length:(NSUInteger)bytes] : [NSData data];
            return [self blobValue:d];
        }
        default:
            return [self nullValue];
    }
}
- (int)bindToStatement:(sqlite3_stmt *)stmt index:(int)idx {
    switch (self.storageType) {
        case SQLITE_INTEGER:
            return sqlite3_bind_int64(stmt, idx, self.intVal);
        case SQLITE_FLOAT:
            return sqlite3_bind_double(stmt, idx, self.doubleVal);
        case SQLITE_TEXT: {
            const char *utf8 = self.textVal ? self.textVal.UTF8String : "";
            return sqlite3_bind_text(stmt, idx, utf8 ?: "", -1, SQLITE_TRANSIENT);
        }
        case SQLITE_BLOB: {
            const void *b = self.blobVal ? self.blobVal.bytes : "";
            int len = (int)(self.blobVal ? self.blobVal.length : 0);
            return sqlite3_bind_blob(stmt, idx, len > 0 ? b : "", len, SQLITE_TRANSIENT);
        }
        default:
            return sqlite3_bind_null(stmt, idx);
    }
}
- (double)numericAsDouble {
    if (self.storageType == SQLITE_INTEGER) return (double)self.intVal;
    if (self.storageType == SQLITE_FLOAT) return self.doubleVal;
    return 0.0;
}
- (NSString *)debugString {
    switch (self.storageType) {
        case SQLITE_INTEGER: return [NSString stringWithFormat:@"%lld", self.intVal];
        case SQLITE_FLOAT:   return [NSString stringWithFormat:@"%.3f", self.doubleVal];
        case SQLITE_TEXT: {
            NSString *s = self.textVal ?: @"";
            if (s.length > 64) s = [[s substringToIndex:64] stringByAppendingString:@"..."];
            return [NSString stringWithFormat:@"\"%@\"", s];
        }
        case SQLITE_BLOB:    return [NSString stringWithFormat:@"<BLOB %luB>", (unsigned long)self.blobVal.length];
        default:             return @"NULL";
    }
}
@end

@interface MIColumnInfo : NSObject {
    NSString *_name;
    NSString *_lowerName;
    NSString *_declaredType;
    BOOL _notNull;
    int _pkIndex;
    NSString *_defaultValue;
}
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *lowerName;
@property (nonatomic, copy) NSString *declaredType;
@property (nonatomic, assign) BOOL notNull;
@property (nonatomic, assign) int pkIndex;
@property (nonatomic, copy, nullable) NSString *defaultValue;
- (BOOL)isFloatLike;
- (BOOL)isNumericLike;
- (BOOL)isBlobLike;
@end

@implementation MIColumnInfo
@synthesize name = _name;
@synthesize lowerName = _lowerName;
@synthesize declaredType = _declaredType;
@synthesize notNull = _notNull;
@synthesize pkIndex = _pkIndex;
@synthesize defaultValue = _defaultValue;
- (BOOL)isFloatLike {
    NSString *u = self.declaredType.uppercaseString;
    return ([u rangeOfString:@"REAL"].location != NSNotFound ||
            [u rangeOfString:@"FLOAT"].location != NSNotFound ||
            [u rangeOfString:@"DOUBLE"].location != NSNotFound);
}
- (BOOL)isNumericLike {
    NSString *u = self.declaredType.uppercaseString;
    return ([u rangeOfString:@"INT"].location != NSNotFound ||
            [u rangeOfString:@"NUM"].location != NSNotFound ||
            [u rangeOfString:@"BOOL"].location != NSNotFound ||
            [self isFloatLike]);
}
- (BOOL)isBlobLike {
    return ([self.declaredType.uppercaseString rangeOfString:@"BLOB"].location != NSNotFound);
}
@end

@interface MITableSchema : NSObject {
    NSString *_name;
    NSString *_lowerName;
    NSString *_createSQL;
    BOOL _isVirtual;
    BOOL _isView;
    NSArray<MIColumnInfo *> *_columns;
    NSSet<NSString *> *_singleUniqueColumnsLower;
}
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *lowerName;
@property (nonatomic, copy) NSString *createSQL;
@property (nonatomic, assign) BOOL isVirtual;
@property (nonatomic, assign) BOOL isView;
@property (nonatomic, strong) NSArray<MIColumnInfo *> *columns;
@property (nonatomic, strong) NSSet<NSString *> *singleUniqueColumnsLower;
@end

@implementation MITableSchema
@synthesize name = _name;
@synthesize lowerName = _lowerName;
@synthesize createSQL = _createSQL;
@synthesize isVirtual = _isVirtual;
@synthesize isView = _isView;
@synthesize columns = _columns;
@synthesize singleUniqueColumnsLower = _singleUniqueColumnsLower;
- (nullable MIColumnInfo *)columnNamedInsensitive:(NSString *)name {
    NSString *target = name.lowercaseString;
    for (MIColumnInfo *c in self.columns) {
        if ([c.lowerName isEqualToString:target]) return c;
    }
    return nil;
}
- (nullable MIColumnInfo *)firstColumnMatchingAny:(NSArray<NSString *> *)candidates {
    for (NSString *cand in candidates) {
        MIColumnInfo *found = [self columnNamedInsensitive:cand];
        if (found) return found;
    }
    return nil;
}
- (nullable MIColumnInfo *)primaryKeyColumn {
    MIColumnInfo *pkOne = nil;
    int pkCount = 0;
    for (MIColumnInfo *c in self.columns) {
        if (c.pkIndex > 0) {
            pkCount++;
            if (c.pkIndex == 1) pkOne = c;
        }
    }
    if (pkCount == 1 && pkOne) return pkOne;
    return nil;
}
- (NSString *)columnSummary {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (MIColumnInfo *c in self.columns) {
        [names addObject:c.name];
    }
    return [names componentsJoinedByString:@", "];
}
@end

@interface MISelectedTemplate : NSObject {
    NSMutableDictionary<NSString *, MIDBValue *> *_itemRow;
    NSMutableDictionary<NSString *, MIDBValue *> *_extraRow;
    NSMutableDictionary<NSString *, MIDBValue *> *_stateRow;
    NSMutableDictionary<NSString *, MIDBValue *> *_storeRow;
    NSMutableDictionary<NSString *, MIDBValue *> *_playbackRow;
    int64_t _itemPID;
    NSString *_title;
    NSString *_location;
    int64_t _baseLocationID;
    int64_t _remoteLocationID;
    NSString *_baseLocationPath;
    NSString *_remoteLocationPath;
}
@property (nonatomic, strong) NSMutableDictionary<NSString *, MIDBValue *> *itemRow;
@property (nonatomic, strong) NSMutableDictionary<NSString *, MIDBValue *> *extraRow;
@property (nonatomic, strong, nullable) NSMutableDictionary<NSString *, MIDBValue *> *stateRow;
@property (nonatomic, strong, nullable) NSMutableDictionary<NSString *, MIDBValue *> *storeRow;
@property (nonatomic, strong, nullable) NSMutableDictionary<NSString *, MIDBValue *> *playbackRow;
@property (nonatomic, assign) int64_t itemPID;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *location;
@property (nonatomic, assign) int64_t baseLocationID;
@property (nonatomic, assign) int64_t remoteLocationID;
@property (nonatomic, copy, nullable) NSString *baseLocationPath;
@property (nonatomic, copy, nullable) NSString *remoteLocationPath;
@end

@implementation MISelectedTemplate
@synthesize itemRow = _itemRow;
@synthesize extraRow = _extraRow;
@synthesize stateRow = _stateRow;
@synthesize storeRow = _storeRow;
@synthesize playbackRow = _playbackRow;
@synthesize itemPID = _itemPID;
@synthesize title = _title;
@synthesize location = _location;
@synthesize baseLocationID = _baseLocationID;
@synthesize remoteLocationID = _remoteLocationID;
@synthesize baseLocationPath = _baseLocationPath;
@synthesize remoteLocationPath = _remoteLocationPath;
@end

#pragma mark - Low-level helpers

static NSString *MIQuoteIdent(NSString *ident) {
    NSString *escaped = [ident stringByReplacingOccurrencesOfString:@"\"" withString:@"\"\""];
    return [NSString stringWithFormat:@"\"%@\"", escaped];
}

static NSError *MIDBError(NSInteger code, NSString *msg) {
    return [NSError errorWithDomain:kMIDBErrorDomain
                               code:code
                           userInfo:@{ NSLocalizedDescriptionKey: msg ?: @"SQLite error" }];
}

static int64_t MIRandomPositiveInt64(void) {
    uint64_t r = 0;
#ifdef __APPLE__
    arc4random_buf(&r, sizeof(r));
#else
    int fd = open("/dev/urandom", O_RDONLY);
    if (fd >= 0) {
        ssize_t n = read(fd, &r, sizeof(r));
        close(fd);
        if (n != (ssize_t)sizeof(r)) r = ((uint64_t)rand() << 32) ^ (uint64_t)rand();
    } else {
        r = ((uint64_t)rand() << 32) ^ (uint64_t)rand();
    }
#endif
    int64_t v = (int64_t)(r & 0x7FFFFFFFFFFFFFFFULL);
    if (v <= 0) v = 1;
    return v;
}

static BOOL MICopyReadOnlySnapshot(NSString *dbPath, NSString *tempRoot, NSString **outTempDir, NSString **outTempDBPath, NSError **error) {
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm createDirectoryAtPath:tempRoot withIntermediateDirectories:YES attributes:nil error:error]) {
        return NO;
    }
    NSString *sub = [tempRoot stringByAppendingPathComponent:
                     [NSString stringWithFormat:@"mi-ro-%@-%lld", MIFormatTimestampForFilename(), MIRandomPositiveInt64() % 100000]];
    if (![fm createDirectoryAtPath:sub withIntermediateDirectories:YES attributes:nil error:error]) {
        return NO;
    }

    NSString *baseName = [dbPath lastPathComponent];
    NSString *destDB = [sub stringByAppendingPathComponent:baseName];
    for (NSString *suffix in @[ @"", @"-wal", @"-shm" ]) {
        NSString *src = [dbPath stringByAppendingString:suffix];
        struct stat st;
        if (lstat(src.fileSystemRepresentation, &st) != 0) {
            if (suffix.length == 0) {
                [fm removeItemAtPath:sub error:NULL];
                if (error) *error = MIDBError(errno, [NSString stringWithFormat:@"DBファイルが見つかりません: %@", src]);
                return NO;
            }
            continue;
        }
        NSString *dst = [destDB stringByAppendingString:suffix];
        int inFd = open(src.fileSystemRepresentation, O_RDONLY);
        if (inFd < 0) {
            int e = errno;
            [fm removeItemAtPath:sub error:NULL];
            if (error) *error = MIDBError(e, [NSString stringWithFormat:@"読み取り不可 (%@): %s", src, strerror(e)]);
            return NO;
        }
        int outFd = open(dst.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
        if (outFd < 0) {
            int e = errno;
            close(inFd);
            [fm removeItemAtPath:sub error:NULL];
            if (error) *error = MIDBError(e, [NSString stringWithFormat:@"一時コピー作成不可 (%@): %s", dst, strerror(e)]);
            return NO;
        }
        uint8_t buf[65536];
        BOOL ok = YES;
        int ce = 0;
        for (;;) {
            ssize_t nr = read(inFd, buf, sizeof(buf));
            if (nr < 0) {
                if (errno == EINTR) continue;
                ok = NO; ce = errno; break;
            }
            if (nr == 0) break;
            ssize_t off = 0;
            while (off < nr) {
                ssize_t nw = write(outFd, buf + off, (size_t)(nr - off));
                if (nw < 0) {
                    if (errno == EINTR) continue;
                    ok = NO; ce = errno; break;
                }
                off += nw;
            }
            if (!ok) break;
        }
        close(inFd);
        close(outFd);
        if (!ok) {
            [fm removeItemAtPath:sub error:NULL];
            if (error) *error = MIDBError(ce, [NSString stringWithFormat:@"読み取りコピー失敗 (%@): %s", src, strerror(ce)]);
            return NO;
        }
    }

    *outTempDir = sub;
    *outTempDBPath = destDB;
    return YES;
}

static BOOL MIExecSQL(sqlite3 *db, NSString *sql, NSString **outErr) {
    char *errMsg = NULL;
    int rc = sqlite3_exec(db, sql.UTF8String, NULL, NULL, &errMsg);
    if (rc != SQLITE_OK) {
        if (outErr) {
            *outErr = [NSString stringWithFormat:@"sqlite rc=%d (%s): %s",
                       rc, sqlite3_errmsg(db), errMsg ?: ""];
        }
        if (errMsg) sqlite3_free(errMsg);
        return NO;
    }
    return YES;
}

static NSArray<MITableSchema *> *MIIntrospectDatabase(sqlite3 *db, BOOL includeViews, NSError **error) {
    const char *sql = includeViews
        ? "SELECT name, type, COALESCE(sql, '') FROM sqlite_master WHERE type IN ('table', 'view') ORDER BY name;"
        : "SELECT name, type, COALESCE(sql, '') FROM sqlite_master WHERE type = 'table' ORDER BY name;";
    sqlite3_stmt *stmt = NULL;
    int rc = sqlite3_prepare_v2(db, sql, -1, &stmt, NULL);
    if (rc != SQLITE_OK) {
        if (error) *error = MIDBError(rc, [NSString stringWithFormat:@"sqlite_master取得失敗: %s", sqlite3_errmsg(db)]);
        return nil;
    }

    NSMutableArray<MITableSchema *> *rawTables = [NSMutableArray array];
    NSMutableSet<NSString *> *virtualNamesLower = [NSMutableSet set];

    while ((rc = sqlite3_step(stmt)) == SQLITE_ROW) {
        const char *cName = (const char *)sqlite3_column_text(stmt, 0);
        const char *cType = (const char *)sqlite3_column_text(stmt, 1);
        const char *cSql  = (const char *)sqlite3_column_text(stmt, 2);
        if (!cName) continue;
        NSString *name = [NSString stringWithUTF8String:cName];
        if (!name.length || [name.lowercaseString hasPrefix:@"sqlite_"]) continue;
        NSString *typeStr = cType ? [NSString stringWithUTF8String:cType] : @"table";
        NSString *sqlStr = cSql ? [NSString stringWithUTF8String:cSql] : @"";

        MITableSchema *ts = [[MITableSchema alloc] init];
        ts.name = name;
        ts.lowerName = name.lowercaseString;
        ts.createSQL = sqlStr;
        ts.isView = [typeStr.lowercaseString isEqualToString:@"view"];
        NSString *upperSQL = sqlStr.uppercaseString;
        ts.isVirtual = ([upperSQL rangeOfString:@"CREATE VIRTUAL TABLE"].location != NSNotFound);
        if (ts.isVirtual) {
            [virtualNamesLower addObject:ts.lowerName];
        }
        [rawTables addObject:ts];
    }
    sqlite3_finalize(stmt);

    NSArray<NSString *> *shadowSuffixes = @[ @"_data", @"_idx", @"_content", @"_docsize", @"_config", @"_segdir", @"_segments", @"_stat" ];
    NSMutableArray<MITableSchema *> *tables = [NSMutableArray array];
    for (MITableSchema *ts in rawTables) {
        BOOL isShadow = NO;
        for (NSString *vName in virtualNamesLower) {
            for (NSString *sfx in shadowSuffixes) {
                if ([ts.lowerName isEqualToString:[vName stringByAppendingString:sfx]]) {
                    isShadow = YES;
                    break;
                }
            }
            if (isShadow) break;
        }
        if (isShadow) continue;

        NSString *pragmaSQL = [NSString stringWithFormat:@"PRAGMA table_info(%@);", MIQuoteIdent(ts.name)];
        sqlite3_stmt *pStmt = NULL;
        NSMutableArray<MIColumnInfo *> *cols = [NSMutableArray array];
        if (sqlite3_prepare_v2(db, pragmaSQL.UTF8String, -1, &pStmt, NULL) == SQLITE_OK) {
            while (sqlite3_step(pStmt) == SQLITE_ROW) {
                const char *colName = (const char *)sqlite3_column_text(pStmt, 1);
                const char *colType = (const char *)sqlite3_column_text(pStmt, 2);
                int notNull = sqlite3_column_int(pStmt, 3);
                const char *dflt = (const char *)sqlite3_column_text(pStmt, 4);
                int pk = sqlite3_column_int(pStmt, 5);
                if (!colName) continue;
                MIColumnInfo *ci = [[MIColumnInfo alloc] init];
                ci.name = [NSString stringWithUTF8String:colName];
                ci.lowerName = ci.name.lowercaseString;
                ci.declaredType = colType ? [NSString stringWithUTF8String:colType] : @"";
                ci.notNull = (notNull != 0);
                ci.defaultValue = dflt ? [NSString stringWithUTF8String:dflt] : nil;
                ci.pkIndex = pk;
                [cols addObject:ci];
            }
            sqlite3_finalize(pStmt);
        }
        ts.columns = cols;

        NSMutableSet<NSString *> *uniqCols = [NSMutableSet set];
        if (!ts.isVirtual && !ts.isView) {
            NSString *idxListSQL = [NSString stringWithFormat:@"PRAGMA index_list(%@);", MIQuoteIdent(ts.name)];
            sqlite3_stmt *ilStmt = NULL;
            if (sqlite3_prepare_v2(db, idxListSQL.UTF8String, -1, &ilStmt, NULL) == SQLITE_OK) {
                while (sqlite3_step(ilStmt) == SQLITE_ROW) {
                    const char *idxName = (const char *)sqlite3_column_text(ilStmt, 1);
                    int isUniq = sqlite3_column_int(ilStmt, 2);
                    if (isUniq && idxName) {
                        NSString *iiSQL = [NSString stringWithFormat:@"PRAGMA index_info(%@);", MIQuoteIdent([NSString stringWithUTF8String:idxName])];
                        sqlite3_stmt *iiStmt = NULL;
                        if (sqlite3_prepare_v2(db, iiSQL.UTF8String, -1, &iiStmt, NULL) == SQLITE_OK) {
                            NSMutableArray<NSString *> *idxCols = [NSMutableArray array];
                            while (sqlite3_step(iiStmt) == SQLITE_ROW) {
                                const char *icName = (const char *)sqlite3_column_text(iiStmt, 2);
                                if (icName) [idxCols addObject:[NSString stringWithUTF8String:icName].lowercaseString];
                            }
                            sqlite3_finalize(iiStmt);
                            if (idxCols.count == 1) {
                                [uniqCols addObject:[idxCols objectAtIndex:0]];
                            }
                        }
                    }
                }
                sqlite3_finalize(ilStmt);
            }
        }
        ts.singleUniqueColumnsLower = uniqCols;
        [tables addObject:ts];
    }

    return tables;
}

static MITableSchema *MIFindTableIn(NSArray<MITableSchema *> *tables, NSArray<NSString *> *names) {
    for (NSString *n in names) {
        NSString *ln = n.lowercaseString;
        for (MITableSchema *t in tables) {
            if ([t.lowerName isEqualToString:ln]) return t;
        }
    }
    return nil;
}

static BOOL MIValueExistsInTable(sqlite3 *db, NSString *tableName, NSString *colName, int64_t val) {
    NSString *sql = [NSString stringWithFormat:@"SELECT 1 FROM %@ WHERE %@ = ? LIMIT 1;",
                     MIQuoteIdent(tableName), MIQuoteIdent(colName)];
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) != SQLITE_OK) {
        return NO;
    }
    sqlite3_bind_int64(stmt, 1, val);
    BOOL exists = (sqlite3_step(stmt) == SQLITE_ROW);
    sqlite3_finalize(stmt);
    return exists;
}

static int64_t MIGenerateMimickedPIDForTable(sqlite3 *db,
                                             NSString *tableName,
                                             NSString *colName,
                                             MITableSchema * _Nullable revTable,
                                             MITableSchema * _Nullable stateTableForItem) {
    int64_t maxVal = 0;
    NSString *maxSQL = [NSString stringWithFormat:@"SELECT COALESCE(MAX(%@), 0) FROM %@;",
                        MIQuoteIdent(colName), MIQuoteIdent(tableName)];
    sqlite3_stmt *mStmt = NULL;
    if (sqlite3_prepare_v2(db, maxSQL.UTF8String, -1, &mStmt, NULL) == SQLITE_OK) {
        if (sqlite3_step(mStmt) == SQLITE_ROW) {
            maxVal = sqlite3_column_int64(mStmt, 0);
        }
        sqlite3_finalize(mStmt);
    }
    if (maxVal < 0) maxVal = 0;

    for (int i = 0; i < 64; i++) {
        int64_t delta = 1 + (MIRandomPositiveInt64() % 100001); // 1 + random(0..100000)
        int64_t cand = (maxVal <= (INT64_MAX - delta)) ? (maxVal + delta) : MIRandomPositiveInt64();
        if (cand <= 0) cand = 1;
        if (MIValueExistsInTable(db, tableName, colName, cand)) {
            if (maxVal <= (INT64_MAX - 100002)) maxVal += 100002;
            continue;
        }
        if (revTable && MIValueExistsInTable(db, revTable.name, @"entity_pid", cand)) {
            if (maxVal <= (INT64_MAX - 100002)) maxVal += 100002;
            continue;
        }
        if (stateTableForItem && [stateTableForItem columnNamedInsensitive:@"persistent_id"] &&
            MIValueExistsInTable(db, stateTableForItem.name, @"persistent_id", cand)) {
            if (maxVal <= (INT64_MAX - 100002)) maxVal += 100002;
            continue;
        }
        return cand;
    }
    return MIRandomPositiveInt64();
}

static NSMutableDictionary<NSString *, MIDBValue *> *MIRowDictionaryFromStmt(sqlite3_stmt *stmt, NSArray<MIColumnInfo *> *cols) {
    NSMutableDictionary<NSString *, MIDBValue *> *row = [NSMutableDictionary dictionary];
    int count = sqlite3_column_count(stmt);
    for (int i = 0; i < count && (NSUInteger)i < cols.count; i++) {
        [row setObject:[MIDBValue valueFromStatement:stmt column:i] forKey:[cols objectAtIndex:(NSUInteger)i].lowerName];
    }
    return row;
}

static NSMutableDictionary<NSString *, MIDBValue *> *MIFetchRowForPID(sqlite3 *db,
                                                                       MITableSchema *table,
                                                                       NSString *keyColName,
                                                                       int64_t pid,
                                                                       BOOL allowAnyFallback) {
    if (!table || !keyColName.length) return nil;
    NSString *sql = [NSString stringWithFormat:@"SELECT * FROM %@ WHERE %@ = ? LIMIT 1;",
                     MIQuoteIdent(table.name), MIQuoteIdent(keyColName)];
    sqlite3_stmt *stmt = NULL;
    NSMutableDictionary<NSString *, MIDBValue *> *row = nil;
    if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) == SQLITE_OK) {
        sqlite3_bind_int64(stmt, 1, pid);
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            row = MIRowDictionaryFromStmt(stmt, table.columns);
        }
        sqlite3_finalize(stmt);
    }
    if (!row && allowAnyFallback) {
        NSString *anySQL = [NSString stringWithFormat:@"SELECT * FROM %@ LIMIT 1;", MIQuoteIdent(table.name)];
        sqlite3_stmt *aStmt = NULL;
        if (sqlite3_prepare_v2(db, anySQL.UTF8String, -1, &aStmt, NULL) == SQLITE_OK) {
            if (sqlite3_step(aStmt) == SQLITE_ROW) {
                row = MIRowDictionaryFromStmt(aStmt, table.columns);
            }
            sqlite3_finalize(aStmt);
        }
    }
    return row;
}

static MIDBValue *MIZeroValueForColumn(MIColumnInfo *ci) {
    if ([ci isFloatLike]) return [MIDBValue doubleValue:0.0];
    return [MIDBValue intValue:0];
}

static MIDBValue *MIClearedValueForColumn(MIColumnInfo *ci) {
    if ([ci isBlobLike]) {
        return ci.notNull ? [MIDBValue blobValue:[NSData data]] : [MIDBValue nullValue];
    }
    if ([ci isNumericLike]) {
        return MIZeroValueForColumn(ci);
    }
    return ci.notNull ? [MIDBValue textValue:@""] : [MIDBValue nullValue];
}

static MIDBValue *MINullOrEmptyTextForColumn(MIColumnInfo *ci) {
    if ([ci isBlobLike]) {
        return ci.notNull ? [MIDBValue blobValue:[NSData data]] : [MIDBValue nullValue];
    }
    if ([ci isNumericLike]) {
        return MIZeroValueForColumn(ci);
    }
    return ci.notNull ? [MIDBValue textValue:@""] : [MIDBValue nullValue];
}

static BOOL MIInsertRowIntoTable(sqlite3 *db,
                                 MITableSchema *table,
                                 NSDictionary<NSString *, MIDBValue *> *row,
                                 BOOL insertOrIgnore,
                                 NSString **outErr) {
    if (!table.columns.count) {
        if (outErr) *outErr = [NSString stringWithFormat:@"テーブル %@ にカラムがありません", table.name];
        return NO;
    }
    NSMutableArray<NSString *> *quotedCols = [NSMutableArray array];
    NSMutableArray<NSString *> *placeholders = [NSMutableArray array];
    NSMutableArray<MIDBValue *> *vals = [NSMutableArray array];

    for (MIColumnInfo *ci in table.columns) {
        MIDBValue *v = [row objectForKey:ci.lowerName] ?: [MIDBValue nullValue];
        // Omit autoincrement/rowid primary key column when caller leaves it NULL
        if (ci.pkIndex > 0 && v.storageType == SQLITE_NULL) {
            continue;
        }
        if (ci.notNull && v.storageType == SQLITE_NULL) {
            v = MIClearedValueForColumn(ci);
        }
        [quotedCols addObject:MIQuoteIdent(ci.name)];
        [placeholders addObject:@"?"];
        [vals addObject:v];
    }

    NSString *verb = insertOrIgnore ? @"INSERT OR IGNORE INTO" : @"INSERT INTO";
    NSString *sql = [NSString stringWithFormat:@"%@ %@ (%@) VALUES (%@);",
                     verb,
                     MIQuoteIdent(table.name),
                     [quotedCols componentsJoinedByString:@", "],
                     [placeholders componentsJoinedByString:@", "]];
    sqlite3_stmt *stmt = NULL;
    int rc = sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL);
    if (rc != SQLITE_OK) {
        if (outErr) *outErr = [NSString stringWithFormat:@"INSERT prepare失敗 (%@): rc=%d %s [cols=%@]",
                               table.name, rc, sqlite3_errmsg(db), [table columnSummary]];
        return NO;
    }
    for (NSUInteger i = 0; i < vals.count; i++) {
        [[vals objectAtIndex:i] bindToStatement:stmt index:(int)(i + 1)];
    }
    rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    if (rc != SQLITE_DONE) {
        if (outErr) *outErr = [NSString stringWithFormat:@"INSERT step失敗 (%@): rc=%d %s", table.name, rc, sqlite3_errmsg(db)];
        return NO;
    }
    return YES;
}

static BOOL MIDeleteRowsIfPresentForKey(sqlite3 *db,
                                         MITableSchema *table,
                                         NSString *keyColName,
                                         int64_t keyVal,
                                         MILogger * _Nullable logger,
                                         NSString **outErr) {
    if (!MIValueExistsInTable(db, table.name, keyColName, keyVal)) return YES;
    NSString *delSQL = [NSString stringWithFormat:@"DELETE FROM %@ WHERE %@ = ?;",
                        MIQuoteIdent(table.name), MIQuoteIdent(keyColName)];
    sqlite3_stmt *dStmt = NULL;
    int rc = sqlite3_prepare_v2(db, delSQL.UTF8String, -1, &dStmt, NULL);
    if (rc != SQLITE_OK) {
        if (outErr) *outErr = [NSString stringWithFormat:@"DELETE prepare失敗 (%@): rc=%d %s",
                               table.name, rc, sqlite3_errmsg(db)];
        return NO;
    }
    sqlite3_bind_int64(dStmt, 1, keyVal);
    rc = sqlite3_step(dStmt);
    sqlite3_finalize(dStmt);
    if (rc != SQLITE_DONE) {
        if (outErr) *outErr = [NSString stringWithFormat:@"DELETE step失敗 (%@): rc=%d %s",
                               table.name, rc, sqlite3_errmsg(db)];
        return NO;
    }
    [logger log:@"[DB] trigger-created row replaced: %@", table.name];
    return YES;
}

static BOOL MIUpsertRowForPID(sqlite3 *db,
                              MITableSchema *table,
                              NSString *keyColName,
                              int64_t keyVal,
                              NSDictionary<NSString *, MIDBValue *> *row,
                              MILogger * _Nullable logger,
                              NSString **outErr) {
    if (!MIDeleteRowsIfPresentForKey(db, table, keyColName, keyVal, logger, outErr)) {
        return NO;
    }
    return MIInsertRowIntoTable(db, table, row, NO, outErr);
}

static BOOL MIPersistentIDExistsForOtherItem(sqlite3 *db, MITableSchema *stateTable, int64_t persistentID, int64_t ownItemPID) {
    NSString *sql = [NSString stringWithFormat:@"SELECT 1 FROM %@ WHERE %@ = ? AND %@ != ? LIMIT 1;",
                     MIQuoteIdent(stateTable.name), MIQuoteIdent(@"persistent_id"), MIQuoteIdent(@"item_pid")];
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) != SQLITE_OK) return NO;
    sqlite3_bind_int64(stmt, 1, persistentID);
    sqlite3_bind_int64(stmt, 2, ownItemPID);
    BOOL exists = (sqlite3_step(stmt) == SQLITE_ROW);
    sqlite3_finalize(stmt);
    return exists;
}

typedef enum {
    MIDateUnitUnixSeconds = 0,
    MIDateUnitUnixMillis,
    MIDateUnitCoreDataSeconds,
    MIDateUnitCoreDataMillis,
    MIDateUnitHFSPlusSeconds
} MIDateUnit;

static MIDateUnit MIDetectDateUnitFromRow(NSDictionary<NSString *, MIDBValue *> *row, NSDictionary<NSString *, MIDBValue *> * _Nullable extraRow) {
    NSArray<NSDictionary *> *sources = extraRow ? @[ row ?: @{}, extraRow ] : @[ row ?: @{} ];
    NSArray<NSString *> *dateCols = @[ @"date_added", @"date_downloaded", @"date_modified", @"date_created", @"date_purchased" ];
    for (NSDictionary *src in sources) {
        for (NSString *k in dateCols) {
            MIDBValue *v = [src objectForKey:k];
            if (!v) continue;
            double d = [v numericAsDouble];
            if (d <= 10000000.0) continue;
            if (d > 1.2e12) return MIDateUnitUnixMillis;
            if (d > 1.0e11) return MIDateUnitCoreDataMillis;
            if (d >= 3.0e9) return MIDateUnitHFSPlusSeconds;
            if (d > 1.3e9) return MIDateUnitUnixSeconds;
            return MIDateUnitCoreDataSeconds;
        }
    }
    // Modern ML3 uses CFAbsoluteTime (CoreData seconds) by default
    return MIDateUnitCoreDataSeconds;
}

static MIDBValue *MICurrentDateValueForColumn(MIColumnInfo *col, MIDateUnit unit, MIDBValue * _Nullable templateVal) {
    double unixNow = [[NSDate date] timeIntervalSince1970];
    double cdNow = unixNow - 978307200.0; // 2001-01-01 epoch
    double result = cdNow;
    switch (unit) {
        case MIDateUnitUnixSeconds:     result = unixNow; break;
        case MIDateUnitUnixMillis:      result = unixNow * 1000.0; break;
        case MIDateUnitCoreDataSeconds: result = cdNow; break;
        case MIDateUnitCoreDataMillis:  result = cdNow * 1000.0; break;
        case MIDateUnitHFSPlusSeconds:  result = unixNow + 2082844800.0; break;
    }
    BOOL useFloat = (templateVal && templateVal.storageType == SQLITE_FLOAT) || [col isFloatLike];
    if (useFloat) {
        return [MIDBValue doubleValue:result];
    }
    return [MIDBValue intValue:(int64_t)llround(result)];
}

static BOOL MIColumnIsTrackCount(NSString *lower) {
    return ([lower isEqualToString:@"track_count"] ||
            [lower isEqualToString:@"song_count"] ||
            [lower isEqualToString:@"item_count"] ||
            [lower isEqualToString:@"num_tracks"] ||
            [lower isEqualToString:@"num_songs"]);
}

static BOOL MIColumnIsPlayedOrSkippedOrRating(NSString *lower) {
    if ([lower rangeOfString:@"play_count"].location != NSNotFound) return YES;
    if ([lower rangeOfString:@"skip_count"].location != NSNotFound) return YES;
    if ([lower rangeOfString:@"user_rating"].location != NSNotFound) return YES;
    if ([lower rangeOfString:@"album_rating"].location != NSNotFound) return YES;
    if ([lower isEqualToString:@"rating"]) return YES;
    if ([lower isEqualToString:@"has_been_played"]) return YES;
    if ([lower rangeOfString:@"date_played"].location != NSNotFound) return YES;
    if ([lower rangeOfString:@"last_played"].location != NSNotFound) return YES;
    if ([lower rangeOfString:@"date_skipped"].location != NSNotFound) return YES;
    if ([lower rangeOfString:@"bookmark_time"].location != NSNotFound) return YES;
    if ([lower isEqualToString:@"remember_bookmark"]) return YES;
    if ([lower isEqualToString:@"significant_amount_has_been_played"]) return YES;
    if ([lower isEqualToString:@"liked_state"] || [lower isEqualToString:@"liked_state_changed_date"]) return YES;
    return NO;
}

static NSString *MISortString(NSString *s) {
    NSString *trimmed = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed ?: @"";
}

static NSString *MIFormatDBValue(NSDictionary<NSString *, MIDBValue *> *row, NSString *key) {
    MIDBValue *v = row ? [row objectForKey:key.lowercaseString] : nil;
    return v ? [v debugString] : @"(absent)";
}

static NSString *MIMediaRootFromDBPath(NSString *dbPath) {
    NSString *iTunesDir = [dbPath stringByDeletingLastPathComponent];
    NSString *controlDir = [[iTunesDir lastPathComponent] isEqualToString:@"iTunes"]
        ? [iTunesDir stringByDeletingLastPathComponent]
        : iTunesDir;
    NSString *mediaRoot = [[controlDir lastPathComponent] isEqualToString:@"iTunes_Control"]
        ? [controlDir stringByDeletingLastPathComponent]
        : [dbPath stringByDeletingLastPathComponent];
    return mediaRoot.length ? mediaRoot : @"/private/var/mobile/Media";
}

static NSString *MIControlDirFromDBPath(NSString *dbPath) {
    NSString *iTunesDir = [dbPath stringByDeletingLastPathComponent];
    if ([[iTunesDir lastPathComponent] isEqualToString:@"iTunes"]) {
        return [iTunesDir stringByDeletingLastPathComponent];
    }
    return [MIMediaRootFromDBPath(dbPath) stringByAppendingPathComponent:@"iTunes_Control"];
}

static NSString *MILookupBaseLocationPath(sqlite3 *db, NSArray<MITableSchema *> *tables, int64_t baseLocID) {
    if (baseLocID < 0) return nil;
    MITableSchema *bl = MIFindTableIn(tables, @[ @"base_location" ]);
    if (!bl) return nil;
    MIColumnInfo *idCol = [bl firstColumnMatchingAny:@[ @"base_location_id", @"id" ]];
    MIColumnInfo *pathCol = [bl firstColumnMatchingAny:@[ @"path", @"base_location" ]];
    if (!idCol || !pathCol) return nil;
    NSMutableDictionary *row = MIFetchRowForPID(db, bl, idCol.name, baseLocID, NO);
    if (!row) return nil;
    MIDBValue *pv = [row objectForKey:pathCol.lowerName];
    return (pv && pv.storageType == SQLITE_TEXT) ? pv.textVal : nil;
}

#pragma mark - Shared Template Selection & Diagnostics

static MISelectedTemplate *MISelectBestTemplateInDatabase(sqlite3 *db,
                                                          NSArray<MITableSchema *> *tables,
                                                          int64_t preferredItemPID,
                                                          MILogger * _Nullable logger,
                                                          NSError **error) {
    MITableSchema *itemTable = MIFindTableIn(tables, @[ @"item", @"items" ]);
    MITableSchema *extraTable = MIFindTableIn(tables, @[ @"item_extra" ]);
    if (!itemTable || !extraTable) {
        if (error) {
            *error = MIDBError(2, [NSString stringWithFormat:@"必須テーブル不足 (item=%@ item_extra=%@)",
                                   itemTable ? itemTable.name : @"MISSING",
                                   extraTable ? extraTable.name : @"MISSING"]);
        }
        return nil;
    }

    MIColumnInfo *itemPK = [itemTable primaryKeyColumn] ?: [itemTable firstColumnMatchingAny:@[ @"item_pid", @"pid", @"id" ]];
    MIColumnInfo *extraPK = [extraTable primaryKeyColumn] ?: [extraTable firstColumnMatchingAny:@[ @"item_pid", @"pid", @"id" ]];
    MIColumnInfo *extraLocCol = [extraTable firstColumnMatchingAny:@[ @"location", @"relative_path", @"path" ]];
    MIColumnInfo *extraTitleCol = [extraTable firstColumnMatchingAny:@[ @"title", @"name" ]];
    if (!itemPK || !extraPK || !extraLocCol || !extraTitleCol) {
        if (error) {
            *error = MIDBError(3, [NSString stringWithFormat:@"必須カラム不足 (itemPK=%@ extraPK=%@ extraLoc=%@ extraTitle=%@; itemCols=[%@]; extraCols=[%@])",
                                   itemPK.name ?: @"MISSING",
                                   extraPK.name ?: @"MISSING",
                                   extraLocCol.name ?: @"MISSING",
                                   extraTitleCol.name ?: @"MISSING",
                                   [itemTable columnSummary],
                                   [extraTable columnSummary]]);
        }
        return nil;
    }

    MITableSchema *stateTable = MIFindTableIn(tables, @[ @"item_state" ]);
    MITableSchema *storeTable = MIFindTableIn(tables, @[ @"item_store" ]);
    MITableSchema *playbackTable = MIFindTableIn(tables, @[ @"item_playback" ]);

    NSMutableArray<NSString *> *selectExprs = [NSMutableArray array];
    for (MIColumnInfo *c in itemTable.columns) {
        [selectExprs addObject:[NSString stringWithFormat:@"i.%@", MIQuoteIdent(c.name)]];
    }
    for (MIColumnInfo *c in extraTable.columns) {
        [selectExprs addObject:[NSString stringWithFormat:@"e.%@", MIQuoteIdent(c.name)]];
    }

    NSString *sql = [NSString stringWithFormat:@"SELECT %@ FROM %@ i JOIN %@ e ON i.%@ = e.%@;",
                     [selectExprs componentsJoinedByString:@", "],
                     MIQuoteIdent(itemTable.name),
                     MIQuoteIdent(extraTable.name),
                     MIQuoteIdent(itemPK.name),
                     MIQuoteIdent(extraPK.name)];

    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) != SQLITE_OK) {
        if (error) *error = MIDBError(sqlite3_errcode(db), [NSString stringWithFormat:@"テンプレート検索SQL失敗: %s", sqlite3_errmsg(db)]);
        return nil;
    }

    NSUInteger nItemCols = itemTable.columns.count;
    NSUInteger nExtraCols = extraTable.columns.count;
    BOOL hasInMyLib = ([itemTable columnNamedInsensitive:@"in_my_library"] != nil);
    BOOL hasMediaType = ([itemTable columnNamedInsensitive:@"media_type"] != nil);

    NSMutableArray<NSMutableDictionary *> *eligible = [NSMutableArray array];
    NSMutableDictionary<NSNumber *, NSNumber *> *mediaTypeCounts = [NSMutableDictionary dictionary];
    NSMutableDictionary *forcedPreferred = nil;

    while (sqlite3_step(stmt) == SQLITE_ROW) {
        NSMutableDictionary<NSString *, MIDBValue *> *iRow = [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, MIDBValue *> *eRow = [NSMutableDictionary dictionary];
        for (NSUInteger idx = 0; idx < nItemCols; idx++) {
            [iRow setObject:[MIDBValue valueFromStatement:stmt column:(int)idx]
                     forKey:[itemTable.columns objectAtIndex:idx].lowerName];
        }
        for (NSUInteger idx = 0; idx < nExtraCols; idx++) {
            [eRow setObject:[MIDBValue valueFromStatement:stmt column:(int)(nItemCols + idx)]
                     forKey:[extraTable.columns objectAtIndex:idx].lowerName];
        }

        MIDBValue *pidV = [iRow objectForKey:itemPK.lowerName];
        int64_t rowPID = pidV ? pidV.intVal : 0;
        MIDBValue *locV = [eRow objectForKey:extraLocCol.lowerName];
        NSString *locStr = (locV && locV.storageType == SQLITE_TEXT) ? locV.textVal : @"";
        if (!locStr.length) continue;

        if (preferredItemPID > 0 && rowPID == preferredItemPID) {
            forcedPreferred = [NSMutableDictionary dictionary];
            [forcedPreferred setObject:@(rowPID) forKey:@"pid"];
            [forcedPreferred setObject:iRow forKey:@"iRow"];
            [forcedPreferred setObject:eRow forKey:@"eRow"];
            [forcedPreferred setObject:locStr forKey:@"loc"];
            break;
        }

        if (hasInMyLib) {
            MIDBValue *iml = [iRow objectForKey:@"in_my_library"];
            if (!iml || iml.intVal != 1) continue;
        }

        int64_t mt = 8;
        if (hasMediaType) {
            MIDBValue *mtv = [iRow objectForKey:@"media_type"];
            mt = mtv ? mtv.intVal : 0;
            NSNumber *mtKey = @(mt);
            NSNumber *prevCnt = [mediaTypeCounts objectForKey:mtKey];
            [mediaTypeCounts setObject:@((prevCnt ? prevCnt.longLongValue : 0) + 1) forKey:mtKey];
        }

        NSMutableDictionary *cand = [NSMutableDictionary dictionary];
        [cand setObject:@(rowPID) forKey:@"pid"];
        [cand setObject:iRow forKey:@"iRow"];
        [cand setObject:eRow forKey:@"eRow"];
        [cand setObject:locStr forKey:@"loc"];
        [cand setObject:@(mt) forKey:@"mt"];
        [eligible addObject:cand];
    }
    sqlite3_finalize(stmt);

    NSDictionary *chosenEntry = forcedPreferred;
    if (!chosenEntry) {
        if (!eligible.count) {
            if (error) {
                *error = MIDBError(4, @"in_my_library=1 かつ item_extra.location 非空のテンプレート候補がDB内に見つかりません");
            }
            return nil;
        }

        // Choose media_type=8 if present among eligible rows, otherwise majority media_type
        int64_t targetMediaType = 8;
        if (hasMediaType) {
            NSNumber *cnt8 = [mediaTypeCounts objectForKey:@(8)];
            if (!cnt8 || cnt8.longLongValue == 0) {
                int64_t bestCnt = -1;
                for (NSNumber *mtKey in mediaTypeCounts) {
                    int64_t cnt = [[mediaTypeCounts objectForKey:mtKey] longLongValue];
                    if (cnt > bestCnt) {
                        bestCnt = cnt;
                        targetMediaType = mtKey.longLongValue;
                    }
                }
            }
        }

        // Aggregate template counts (never log non-chosen titles)
        NSMutableDictionary<NSString *, NSNumber *> *byBaseLoc = [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, NSNumber *> *byExt = [NSMutableDictionary dictionary];
        NSUInteger targetCount = 0;
        for (NSDictionary *cand in eligible) {
            if (hasMediaType && [[cand objectForKey:@"mt"] longLongValue] != targetMediaType) continue;
            targetCount++;
            NSDictionary *ir = [cand objectForKey:@"iRow"];
            int64_t bl = [ir objectForKey:@"base_location_id"] ? [[ir objectForKey:@"base_location_id"] intVal] : 0;
            NSString *blKey = [NSString stringWithFormat:@"%lld", bl];
            NSNumber *prevBL = [byBaseLoc objectForKey:blKey];
            [byBaseLoc setObject:@((prevBL ? prevBL.longLongValue : 0) + 1) forKey:blKey];

            NSString *loc = [cand objectForKey:@"loc"] ?: @"";
            NSString *ext = loc.pathExtension.lowercaseString;
            NSString *extKey = ext.length ? ext : @"(none)";
            NSNumber *prevExt = [byExt objectForKey:extKey];
            [byExt setObject:@((prevExt ? prevExt.longLongValue : 0) + 1) forKey:extKey];
        }
        if (logger) {
            NSMutableArray<NSString *> *blKeys = [NSMutableArray array];
            for (NSString *k in byBaseLoc) [blKeys addObject:k];
            [blKeys sortUsingSelector:@selector(compare:)];
            NSMutableArray<NSString *> *blParts = [NSMutableArray array];
            for (NSString *k in blKeys) [blParts addObject:[NSString stringWithFormat:@"%@=%@", k, [byBaseLoc objectForKey:k]]];

            NSMutableArray<NSString *> *extKeys = [NSMutableArray array];
            for (NSString *k in byExt) [extKeys addObject:k];
            [extKeys sortUsingSelector:@selector(compare:)];
            NSMutableArray<NSString *> *extParts = [NSMutableArray array];
            for (NSString *k in extKeys) [extParts addObject:[NSString stringWithFormat:@"%@=%@", k, [byExt objectForKey:k]]];

            [logger log:@"[Template][Summary] eligible=%lu targetMediaType=%lld byBaseLocation={%@}",
             (unsigned long)targetCount, targetMediaType, [blParts componentsJoinedByString:@", "]];
            [logger log:@"[Template][Summary] byExtension={%@}", [extParts componentsJoinedByString:@", "]];
        }

        int bestScore = 0x3FFFFFFF;
        for (NSDictionary *cand in eligible) {
            if (hasMediaType && [[cand objectForKey:@"mt"] longLongValue] != targetMediaType) {
                continue;
            }
            int64_t pid = [[cand objectForKey:@"pid"] longLongValue];
            NSDictionary *ir = [cand objectForKey:@"iRow"];
            int64_t bl = [ir objectForKey:@"base_location_id"] ? [[ir objectForKey:@"base_location_id"] intVal] : 0;
            int baseLocScore = (bl == 250) ? 0 : ((bl == 200) ? 100000 : 200000);

            NSString *loc = [cand objectForKey:@"loc"];
            NSString *ext = loc.pathExtension.lowercaseString;

            int extScore = 1000;
            if ([ext isEqualToString:@"mp3"]) extScore = 0;
            else if ([ext isEqualToString:@"m4a"]) extScore = 100;
            else if ([ext isEqualToString:@"aac"]) extScore = 200;
            else if ([ext isEqualToString:@"wav"] || [ext isEqualToString:@"aiff"] ||
                     [ext isEqualToString:@"alac"] || [ext isEqualToString:@"flac"]) extScore = 400;

            NSMutableDictionary *sRow = stateTable ? MIFetchRowForPID(db, stateTable, @"item_pid", pid, NO) : nil;
            NSMutableDictionary *stRow = storeTable ? MIFetchRowForPID(db, storeTable, @"item_pid", pid, NO) : nil;

            int64_t stateProt = sRow ? [[sRow objectForKey:@"is_protected"] intVal] : 0;
            int64_t storeProt = stRow ? [[stRow objectForKey:@"is_protected"] intVal] : 0;
            int64_t storeSub = stRow ? [[stRow objectForKey:@"is_subscription"] intVal] : 0;

            int protScore = (stateProt != 0 || storeProt != 0) ? 10000 : 0;
            int subScore = (storeSub != 0) ? 50 : 0;
            int pathBonus = ([loc rangeOfString:@"Music/Downloads"].location != NSNotFound ||
                             [loc rangeOfString:@"/F"].location != NSNotFound ||
                             [loc hasPrefix:@"F"]) ? -5 : 0;

            int totalScore = baseLocScore + protScore + extScore + subScore + pathBonus;
            if (totalScore < bestScore) {
                bestScore = totalScore;
                NSMutableDictionary *copyCand = [cand mutableCopy];
                if (sRow) [copyCand setObject:sRow forKey:@"sRow"];
                if (stRow) [copyCand setObject:stRow forKey:@"stRow"];
                chosenEntry = copyCand;
                if (totalScore <= -5) break; // base_location_id=250 + unprotected .mp3 found
            }
        }
        if (!chosenEntry) {
            if (error) *error = MIDBError(5, @"対象media_typeのテンプレート行が選択できませんでした");
            return nil;
        }
    }

    int64_t pid = [[chosenEntry objectForKey:@"pid"] longLongValue];
    NSMutableDictionary<NSString *, MIDBValue *> *iRow = [chosenEntry objectForKey:@"iRow"];
    NSMutableDictionary<NSString *, MIDBValue *> *eRow = [chosenEntry objectForKey:@"eRow"];
    NSMutableDictionary<NSString *, MIDBValue *> *sRow = [chosenEntry objectForKey:@"sRow"]
        ?: (stateTable ? MIFetchRowForPID(db, stateTable, @"item_pid", pid, NO) : nil);
    NSMutableDictionary<NSString *, MIDBValue *> *stRow = [chosenEntry objectForKey:@"stRow"]
        ?: (storeTable ? MIFetchRowForPID(db, storeTable, @"item_pid", pid, NO) : nil);
    NSMutableDictionary<NSString *, MIDBValue *> *pbRow = playbackTable ? MIFetchRowForPID(db, playbackTable, @"item_pid", pid, NO) : nil;

    NSString *title = [[eRow objectForKey:extraTitleCol.lowerName] textVal] ?: @"";
    NSString *loc = [chosenEntry objectForKey:@"loc"] ?: @"";
    int64_t baseLocID = [iRow objectForKey:@"base_location_id"] ? [[iRow objectForKey:@"base_location_id"] intVal] : 0;
    int64_t remoteLocID = [iRow objectForKey:@"remote_location_id"] ? [[iRow objectForKey:@"remote_location_id"] intVal] : 0;
    NSString *baseLocPath = MILookupBaseLocationPath(db, tables, baseLocID);
    NSString *remoteLocPath = (remoteLocID != baseLocID && remoteLocID > 0)
        ? MILookupBaseLocationPath(db, tables, remoteLocID)
        : nil;

    MISelectedTemplate *tmpl = [[MISelectedTemplate alloc] init];
    tmpl.itemRow = iRow;
    tmpl.extraRow = eRow;
    tmpl.stateRow = sRow;
    tmpl.storeRow = stRow;
    tmpl.playbackRow = pbRow;
    tmpl.itemPID = pid;
    tmpl.title = title;
    tmpl.location = loc;
    tmpl.baseLocationID = baseLocID;
    tmpl.remoteLocationID = remoteLocID;
    tmpl.baseLocationPath = baseLocPath;
    tmpl.remoteLocationPath = remoteLocPath;

    if (logger) {
        [logger log:@"[Template] 選択: item_pid=%lld title=\"%@\" media_type=%@ base_location_id=%lld (path=\"%@\") remote_location_id=%lld",
         pid,
         title,
         MIFormatDBValue(iRow, @"media_type"),
         baseLocID,
         baseLocPath ?: @"(none)",
         remoteLocID];
        [logger log:@"[Template][extra] location=%@ media_kind=%@ location_kind_id=%@ file_size=%@ total_time_ms=%@",
         MIFormatDBValue(eRow, @"location"),
         MIFormatDBValue(eRow, @"media_kind"),
         MIFormatDBValue(eRow, @"location_kind_id"),
         MIFormatDBValue(eRow, @"file_size"),
         MIFormatDBValue(eRow, @"total_time_ms")];
        if (sRow) {
            [logger log:@"[Template][state] location=%@ persistent_id=%@ is_protected=%@ is_library_added=%@",
             MIFormatDBValue(sRow, @"location"),
             MIFormatDBValue(sRow, @"persistent_id"),
             MIFormatDBValue(sRow, @"is_protected"),
             MIFormatDBValue(sRow, @"is_library_added")];
        } else {
            [logger log:@"[Template][state] (row/table absent for item_pid=%lld)", pid];
        }
        if (stRow) {
            [logger log:@"[Template][store] cloud_status=%@ is_subscription=%@ is_protected=%@",
             MIFormatDBValue(stRow, @"cloud_status"),
             MIFormatDBValue(stRow, @"is_subscription"),
             MIFormatDBValue(stRow, @"is_protected")];
        } else {
            [logger log:@"[Template][store] (row/table absent for item_pid=%lld)", pid];
        }
        if (pbRow) {
            [logger log:@"[Template][playback] format=%@ codec_type=%@ audio_format=%@ duration=%@ bit_rate=%@",
             MIFormatDBValue(pbRow, @"format"),
             MIFormatDBValue(pbRow, @"codec_type"),
             MIFormatDBValue(pbRow, @"audio_format"),
             MIFormatDBValue(pbRow, @"duration"),
             MIFormatDBValue(pbRow, @"bit_rate")];
        } else {
            [logger log:@"[Template][playback] (row/table absent for item_pid=%lld)", pid];
        }
    }

    return tmpl;
}

static void MIAddUniqueCandidate(NSMutableArray<NSString *> *list, NSString *cand) {
    if (!cand.length) return;
    if (![list containsObject:cand]) {
        [list addObject:cand];
    }
}

static NSArray<NSString *> *MIBuildCandidateTemplatePaths(NSString *mediaRoot, MISelectedTemplate *tmpl) {
    NSMutableArray<NSString *> *cands = [NSMutableArray array];
    NSString *loc = tmpl.location ?: @"";
    if (!loc.length) return cands;

    if ([loc hasPrefix:@"/"]) {
        MIAddUniqueCandidate(cands, loc);
    }

    NSString *relLoc = loc;
    while ([relLoc hasPrefix:@"/"]) {
        relLoc = [relLoc substringFromIndex:1];
    }
    NSString *baseName = [loc lastPathComponent];

    if (relLoc.length) {
        MIAddUniqueCandidate(cands, [mediaRoot stringByAppendingPathComponent:relLoc]);
        MIAddUniqueCandidate(cands, [[mediaRoot stringByAppendingPathComponent:@"Music"] stringByAppendingPathComponent:relLoc]);
        MIAddUniqueCandidate(cands, [[[mediaRoot stringByAppendingPathComponent:@"iTunes_Control"] stringByAppendingPathComponent:@"Music"] stringByAppendingPathComponent:relLoc]);
        MIAddUniqueCandidate(cands, [[mediaRoot stringByAppendingPathComponent:@"iTunes_Control"] stringByAppendingPathComponent:relLoc]);
    }

    if (tmpl.baseLocationPath.length) {
        NSString *blDir = [mediaRoot stringByAppendingPathComponent:tmpl.baseLocationPath];
        if (relLoc.length) MIAddUniqueCandidate(cands, [blDir stringByAppendingPathComponent:relLoc]);
        if (baseName.length) MIAddUniqueCandidate(cands, [blDir stringByAppendingPathComponent:baseName]);
    }
    if (tmpl.remoteLocationPath.length) {
        NSString *rlDir = [mediaRoot stringByAppendingPathComponent:tmpl.remoteLocationPath];
        if (relLoc.length) MIAddUniqueCandidate(cands, [rlDir stringByAppendingPathComponent:relLoc]);
        if (baseName.length) MIAddUniqueCandidate(cands, [rlDir stringByAppendingPathComponent:baseName]);
    }

    if (baseName.length) {
        MIAddUniqueCandidate(cands, [[[mediaRoot stringByAppendingPathComponent:@"Music"] stringByAppendingPathComponent:@"Downloads"] stringByAppendingPathComponent:baseName]);
        MIAddUniqueCandidate(cands, [[[mediaRoot stringByAppendingPathComponent:@"Music"] stringByAppendingPathComponent:@"Cache"] stringByAppendingPathComponent:baseName]);
    }

    return cands;
}

static NSString *MIReplaceBasenamePreservingPrefix(NSString *templateLoc, NSString *filename) {
    if (!templateLoc.length) return filename;
    const char *utf8 = templateLoc.UTF8String;
    if (!utf8) return filename;
    const char *slash = strrchr(utf8, '/');
    if (!slash) {
        return filename;
    }
    size_t prefixLen = (size_t)(slash - utf8 + 1);
    NSString *prefix = [[NSString alloc] initWithBytes:utf8 length:prefixLen encoding:NSUTF8StringEncoding];
    return [prefix stringByAppendingString:filename];
}

#pragma mark - MIDBCore Implementation

@implementation MIDBCore

+ (BOOL)dumpSchemaFromDatabaseAtPath:(NSString *)dbPath
                       tempCopyDir:(NSString *)tempCopyDir
                    outputFilePath:(NSString *)outputFilePath
                            logger:(MILogger *)logger
                             error:(NSError **)error {
    NSString *openPath = dbPath;
    NSString *createdTempSubdir = nil;
    if (tempCopyDir.length > 0) {
        if (!MICopyReadOnlySnapshot(dbPath, tempCopyDir, &createdTempSubdir, &openPath, error)) {
            return NO;
        }
    }

    sqlite3 *db = NULL;
    int rc = sqlite3_open_v2(openPath.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY, NULL);
    if (rc != SQLITE_OK || !db) {
        if (error) *error = MIDBError(rc, [NSString stringWithFormat:@"SQLite読み取りオープン失敗 (%@): %s", openPath, db ? sqlite3_errmsg(db) : "alloc fail"]);
        if (db) sqlite3_close(db);
        if (createdTempSubdir) [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
        return NO;
    }

    sqlite3_busy_timeout(db, 3000);
    NSError *introErr = nil;
    NSArray<MITableSchema *> *tables = MIIntrospectDatabase(db, YES, &introErr);
    if (!tables) {
        sqlite3_close(db);
        if (createdTempSubdir) [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
        if (error) *error = introErr;
        return NO;
    }

    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"# MusicImporter Schema Dump\n"];
    [out appendFormat:@"# Database: %@\n", dbPath];
    [out appendFormat:@"# Timestamp: %@\n", MIFormatTimestampForFilename()];
    [out appendFormat:@"# Tables/Views count: %lu\n\n", (unsigned long)tables.count];

    for (MITableSchema *ts in tables) {
        NSString *cntStr = @"?";
        NSString *cntSQL = [NSString stringWithFormat:@"SELECT COUNT(*) FROM %@;", MIQuoteIdent(ts.name)];
        sqlite3_stmt *cStmt = NULL;
        if (sqlite3_prepare_v2(db, cntSQL.UTF8String, -1, &cStmt, NULL) == SQLITE_OK) {
            if (sqlite3_step(cStmt) == SQLITE_ROW) {
                cntStr = [NSString stringWithFormat:@"%lld", sqlite3_column_int64(cStmt, 0)];
            }
            sqlite3_finalize(cStmt);
        } else {
            cntStr = [NSString stringWithFormat:@"ERR(%s)", sqlite3_errmsg(db)];
        }

        [out appendFormat:@"== %@ (%@%s) rows=%@ ==\n",
         ts.name,
         ts.isView ? @"VIEW" : @"TABLE",
         ts.isVirtual ? ", VIRTUAL" : "",
         cntStr];
        if (ts.createSQL.length) {
            [out appendFormat:@"  SQL: %@\n", ts.createSQL];
        }
        for (MIColumnInfo *ci in ts.columns) {
            [out appendFormat:@"  - %@ : %@%@%@%@\n",
             ci.name,
             ci.declaredType.length ? ci.declaredType : @"(untyped)",
             ci.pkIndex > 0 ? [NSString stringWithFormat:@" [PK#%d]", ci.pkIndex] : @"",
             ci.notNull ? @" NOT NULL" : @"",
             ci.defaultValue.length ? [NSString stringWithFormat:@" DEFAULT %@", ci.defaultValue] : @""];
        }

        if ([ts.lowerName isEqualToString:@"base_location"] ||
            [ts.lowerName isEqualToString:@"item"] ||
            [ts.lowerName isEqualToString:@"item_extra"] ||
            [ts.lowerName isEqualToString:@"item_playback"] ||
            [ts.lowerName isEqualToString:@"item_state"] ||
            [ts.lowerName isEqualToString:@"item_store"] ||
            [ts.lowerName isEqualToString:@"album"] ||
            [ts.lowerName isEqualToString:@"item_artist"] ||
            [ts.lowerName isEqualToString:@"album_artist"]) {
            NSString *sampleSQL = [NSString stringWithFormat:@"SELECT * FROM %@ LIMIT 3;", MIQuoteIdent(ts.name)];
            sqlite3_stmt *sStmt = NULL;
            if (sqlite3_prepare_v2(db, sampleSQL.UTF8String, -1, &sStmt, NULL) == SQLITE_OK) {
                int rowNum = 0;
                while (sqlite3_step(sStmt) == SQLITE_ROW) {
                    rowNum++;
                    NSMutableArray<NSString *> *pairs = [NSMutableArray array];
                    int cc = sqlite3_column_count(sStmt);
                    for (int i = 0; i < cc; i++) {
                        MIDBValue *v = [MIDBValue valueFromStatement:sStmt column:i];
                        if (v.storageType == SQLITE_NULL) continue;
                        const char *cn = sqlite3_column_name(sStmt, i);
                        [pairs addObject:[NSString stringWithFormat:@"%s=%@", cn ?: "?", [v debugString]]];
                    }
                    [out appendFormat:@"  Sample#%d: %@\n", rowNum, [pairs componentsJoinedByString:@", "]];
                }
                sqlite3_finalize(sStmt);
            }
        }
        [out appendString:@"\n"];
        [logger log:@"[Schema] %@ (%lu cols, rows=%@)", ts.name, (unsigned long)ts.columns.count, cntStr];
    }

    // Dump sqlite_master indexes (name, tbl_name, sql)
    {
        sqlite3_stmt *idxStmt = NULL;
        if (sqlite3_prepare_v2(db, "SELECT name, tbl_name, COALESCE(sql, '') FROM sqlite_master WHERE type = 'index' ORDER BY tbl_name, name;", -1, &idxStmt, NULL) == SQLITE_OK) {
            NSMutableArray<NSString *> *idxLines = [NSMutableArray array];
            while (sqlite3_step(idxStmt) == SQLITE_ROW) {
                const char *nm = (const char *)sqlite3_column_text(idxStmt, 0);
                const char *tb = (const char *)sqlite3_column_text(idxStmt, 1);
                const char *sq = (const char *)sqlite3_column_text(idxStmt, 2);
                NSString *sName = nm ? [NSString stringWithUTF8String:nm] : @"?";
                NSString *sTbl = tb ? [NSString stringWithUTF8String:tb] : @"?";
                NSString *sSql = (sq && sq[0]) ? [NSString stringWithUTF8String:sq] : @"(autoindex)";
                NSString *line = [NSString stringWithFormat:@"%@ on %@: %@", sName, sTbl, sSql];
                [idxLines addObject:line];
                [logger log:@"[Schema][Index] %@", line];
            }
            sqlite3_finalize(idxStmt);
            [out appendFormat:@"== INDEXES (%lu) ==\n", (unsigned long)idxLines.count];
            for (NSString *ln in idxLines) {
                [out appendFormat:@"  - %@\n", ln];
            }
            [out appendString:@"\n"];
        }
    }

    // Dump sqlite_master triggers (name, tbl_name, sql)
    {
        sqlite3_stmt *trgStmt = NULL;
        if (sqlite3_prepare_v2(db, "SELECT name, tbl_name, COALESCE(sql, '') FROM sqlite_master WHERE type = 'trigger' ORDER BY tbl_name, name;", -1, &trgStmt, NULL) == SQLITE_OK) {
            NSMutableArray<NSString *> *trgLines = [NSMutableArray array];
            while (sqlite3_step(trgStmt) == SQLITE_ROW) {
                const char *nm = (const char *)sqlite3_column_text(trgStmt, 0);
                const char *tb = (const char *)sqlite3_column_text(trgStmt, 1);
                const char *sq = (const char *)sqlite3_column_text(trgStmt, 2);
                NSString *sName = nm ? [NSString stringWithUTF8String:nm] : @"?";
                NSString *sTbl = tb ? [NSString stringWithUTF8String:tb] : @"?";
                NSString *sSql = sq ? [NSString stringWithUTF8String:sq] : @"";
                NSString *line = [NSString stringWithFormat:@"%@ on %@: %@", sName, sTbl, sSql];
                [trgLines addObject:line];
                [logger log:@"[Schema][Trigger] %@", line];
            }
            sqlite3_finalize(trgStmt);
            [out appendFormat:@"== TRIGGERS (%lu) ==\n", (unsigned long)trgLines.count];
            for (NSString *ln in trgLines) {
                [out appendFormat:@"  - %@\n", ln];
            }
            [out appendString:@"\n"];
        }
    }

    // Dump _MLDatabaseProperties keys + value lengths only (never log values)
    MITableSchema *mlPropsTbl = MIFindTableIn(tables, @[ @"_MLDatabaseProperties" ]);
    if (mlPropsTbl) {
        sqlite3_stmt *mpStmt = NULL;
        if (sqlite3_prepare_v2(db, "SELECT key, LENGTH(COALESCE(value, '')) FROM \"_MLDatabaseProperties\" ORDER BY key;", -1, &mpStmt, NULL) == SQLITE_OK) {
            NSMutableArray<NSString *> *mpLines = [NSMutableArray array];
            while (sqlite3_step(mpStmt) == SQLITE_ROW) {
                const char *k = (const char *)sqlite3_column_text(mpStmt, 0);
                int64_t vlen = sqlite3_column_int64(mpStmt, 1);
                NSString *sKey = k ? [NSString stringWithUTF8String:k] : @"?";
                NSString *line = [NSString stringWithFormat:@"%@ (valueLen=%lld)", sKey, (long long)vlen];
                [mpLines addObject:line];
                [logger log:@"[Schema][MLProp] %@", line];
            }
            sqlite3_finalize(mpStmt);
            [out appendFormat:@"== _MLDatabaseProperties KEYS (%lu) ==\n", (unsigned long)mpLines.count];
            for (NSString *ln in mpLines) {
                [out appendFormat:@"  - %@\n", ln];
            }
            [out appendString:@"\n"];
        }
    }

    sqlite3_close(db);
    if (createdTempSubdir) {
        [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
    }

    NSString *parent = [outputFilePath stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:parent withIntermediateDirectories:YES attributes:nil error:NULL];

    BOOL wrote = [out writeToFile:outputFilePath atomically:YES encoding:NSUTF8StringEncoding error:error];
    if (wrote) {
        [logger log:@"[Schema] ダンプ保存完了: %@", outputFilePath];
    }
    return wrote;
}

+ (nullable NSString *)integrityCheckDatabaseAtPath:(NSString *)dbPath
                                        tempCopyDir:(NSString *)tempCopyDir
                                              error:(NSError **)error {
    NSString *openPath = dbPath;
    NSString *createdTempSubdir = nil;
    if (tempCopyDir.length > 0) {
        if (!MICopyReadOnlySnapshot(dbPath, tempCopyDir, &createdTempSubdir, &openPath, error)) {
            return nil;
        }
    }

    sqlite3 *db = NULL;
    int rc = sqlite3_open_v2(openPath.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY, NULL);
    if (rc != SQLITE_OK || !db) {
        if (error) *error = MIDBError(rc, [NSString stringWithFormat:@"integrity_check open失敗: %s", db ? sqlite3_errmsg(db) : "alloc"]);
        if (db) sqlite3_close(db);
        if (createdTempSubdir) [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
        return nil;
    }

    sqlite3_busy_timeout(db, 3000);
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, "PRAGMA integrity_check;", -1, &stmt, NULL) == SQLITE_OK) {
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            const char *txt = (const char *)sqlite3_column_text(stmt, 0);
            if (txt) [lines addObject:[NSString stringWithUTF8String:txt]];
        }
        sqlite3_finalize(stmt);
    } else {
        if (error) *error = MIDBError(sqlite3_errcode(db), [NSString stringWithUTF8String:sqlite3_errmsg(db)]);
        sqlite3_close(db);
        if (createdTempSubdir) [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
        return nil;
    }

    sqlite3_close(db);
    if (createdTempSubdir) {
        [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
    }
    return [lines componentsJoinedByString:@"; "] ?: @"";
}

+ (nullable MITemplateResolution *)inspectTemplateForDatabaseAtPath:(NSString *)dbPath
                                                        tempCopyDir:(NSString *)tempCopyDir
                                                          mediaRoot:(NSString *)mediaRoot
                                                         grantBlock:(MIDBPathGrantBlock)grantBlock
                                                             logger:(MILogger *)logger
                                                              error:(NSError **)error {
    NSString *openPath = dbPath;
    NSString *createdTempSubdir = nil;
    if (tempCopyDir.length > 0) {
        if (!MICopyReadOnlySnapshot(dbPath, tempCopyDir, &createdTempSubdir, &openPath, error)) {
            return nil;
        }
    }

    sqlite3 *db = NULL;
    int rc = sqlite3_open_v2(openPath.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY, NULL);
    if (rc != SQLITE_OK || !db) {
        if (error) *error = MIDBError(rc, [NSString stringWithFormat:@"DB読み取りオープン失敗 (%@): %s", openPath, db ? sqlite3_errmsg(db) : "alloc"]);
        if (db) sqlite3_close(db);
        if (createdTempSubdir) [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
        return nil;
    }

    sqlite3_busy_timeout(db, 3000);
    NSError *introErr = nil;
    NSArray<MITableSchema *> *tables = MIIntrospectDatabase(db, NO, &introErr);
    if (!tables) {
        sqlite3_close(db);
        if (createdTempSubdir) [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
        if (error) *error = introErr;
        return nil;
    }

    NSError *selErr = nil;
    MISelectedTemplate *tmpl = MISelectBestTemplateInDatabase(db, tables, 0, logger, &selErr);
    sqlite3_close(db);
    if (createdTempSubdir) {
        [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
    }

    if (!tmpl) {
        if (error) *error = selErr ?: MIDBError(1, @"テンプレート選択失敗");
        return nil;
    }

    NSString *resolvedMediaRoot = mediaRoot.length ? mediaRoot : MIMediaRootFromDBPath(dbPath);
    NSString *controlDir = MIControlDirFromDBPath(dbPath);
    NSArray<NSString *> *cands = MIBuildCandidateTemplatePaths(resolvedMediaRoot, tmpl);

    NSString *foundPath = nil;
    for (NSString *cand in cands) {
        struct stat st;
        if (stat(cand.fileSystemRepresentation, &st) != 0 && (errno == EACCES || errno == EPERM) && grantBlock) {
            grantBlock([cand stringByDeletingLastPathComponent], NULL);
        }
        if (stat(cand.fileSystemRepresentation, &st) == 0) {
            if (S_ISREG(st.st_mode)) {
                [logger log:@"[TemplatePath] try %@ -> FOUND regular file (%lld B)", cand, (long long)st.st_size];
                foundPath = cand;
                break;
            } else if (S_ISDIR(st.st_mode)) {
                [logger log:@"[TemplatePath] try %@ -> FOUND directory/package (mode=0%o)", cand, (unsigned int)st.st_mode];
                foundPath = cand;
                break;
            } else {
                [logger log:@"[TemplatePath] try %@ -> UNSUPPORTED FILE TYPE (mode=0%o)", cand, (unsigned int)st.st_mode];
            }
        } else {
            [logger log:@"[TemplatePath] try %@ -> MISS (errno=%d: %s)", cand, errno, strerror(errno)];
        }
    }

    MITemplateResolution *res = [[MITemplateResolution alloc] init];
    res.templateItemPID = tmpl.itemPID;
    res.templateTitle = tmpl.title;
    res.templateLocation = tmpl.location;
    res.baseLocationPath = tmpl.baseLocationPath;
    res.baseLocationID = tmpl.baseLocationID;
    res.remoteLocationID = tmpl.remoteLocationID;
    res.destinationDirectory = foundPath ? [foundPath stringByDeletingLastPathComponent] : [[controlDir stringByAppendingPathComponent:@"Music"] stringByAppendingPathComponent:@"F00"];
    res.mediaRoot = resolvedMediaRoot;
    res.candidatesTried = cands;

    if (foundPath) {
        res.resolvedTemplateFilePath = foundPath;
        res.destinationDirectory = [foundPath stringByDeletingLastPathComponent];
        res.usedFallback = NO;
        [logger log:@"[TemplatePath] 解決成功: templateFile=%@ destDir=%@", res.resolvedTemplateFilePath, res.destinationDirectory];
    } else {
        NSString *fallbackDir = [[controlDir stringByAppendingPathComponent:@"Music"] stringByAppendingPathComponent:@"F00"];
        res.resolvedTemplateFilePath = nil;
        res.destinationDirectory = fallbackDir;
        res.usedFallback = YES;
        [logger log:@"[TemplatePath][FALLBACK警告] テンプレート実ファイルがディスク上で見つかりませんでした。iTunes_Control/Music/F00 へフォールバックします: destDir=%@ (location=\"F00/<filename>\")", fallbackDir];
    }

    return res;
}

+ (NSString *)deriveLocationFromTemplate:(MITemplateResolution *)resolution filename:(NSString *)filename {
    if (!resolution || resolution.usedFallback || !resolution.templateLocation.length) {
        return [NSString stringWithFormat:@"F00/%@", filename];
    }
    return MIReplaceBasenamePreservingPrefix(resolution.templateLocation, filename);
}

#pragma mark - Track Insertion (Real ML3 Schema)

+ (BOOL)cloneEntityRevisionRowsInDB:(sqlite3 *)db
                      revisionTable:(MITableSchema *)revTable
                              pairs:(NSArray<NSDictionary *> *)pairs
                             logger:(MILogger *)logger
                              error:(NSString **)outErr {
    if (!revTable) return YES;
    MIColumnInfo *entityCol = [revTable columnNamedInsensitive:@"entity_pid"];
    MIColumnInfo *revPK = [revTable primaryKeyColumn] ?: [revTable columnNamedInsensitive:@"revision"];
    if (!entityCol) {
        [logger log:@"[DB][警告] entity_revision に entity_pid カラムがないためスキップ"];
        return YES;
    }

    for (NSDictionary *pair in pairs) {
        NSString *label = [pair objectForKey:@"label"] ?: @"entity";
        int64_t oldPID = [[pair objectForKey:@"oldPID"] longLongValue];
        int64_t newPID = [[pair objectForKey:@"newPID"] longLongValue];
        if (oldPID == 0 || newPID == 0) continue;

        NSString *fetchSQL = [NSString stringWithFormat:@"SELECT * FROM %@ WHERE %@ = ?;",
                              MIQuoteIdent(revTable.name), MIQuoteIdent(entityCol.name)];
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(db, fetchSQL.UTF8String, -1, &stmt, NULL) != SQLITE_OK) {
            if (outErr) *outErr = [NSString stringWithFormat:@"entity_revision SELECT準備失敗: %s", sqlite3_errmsg(db)];
            return NO;
        }
        sqlite3_bind_int64(stmt, 1, oldPID);
        NSMutableArray<NSMutableDictionary<NSString *, MIDBValue *> *> *rows = [NSMutableArray array];
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [rows addObject:MIRowDictionaryFromStmt(stmt, revTable.columns)];
        }
        sqlite3_finalize(stmt);

        NSUInteger insertedCount = 0;
        for (NSMutableDictionary<NSString *, MIDBValue *> *rRow in rows) {
            NSMutableDictionary<NSString *, MIDBValue *> *cloned = [rRow mutableCopy];
            if (revPK) {
                // Force NULL so MIInsertRowIntoTable omits the autoincrement PK
                [cloned setObject:[MIDBValue nullValue] forKey:revPK.lowerName];
            }
            [cloned setObject:[MIDBValue intValue:newPID] forKey:entityCol.lowerName];
            NSString *insErr = nil;
            if (!MIInsertRowIntoTable(db, revTable, cloned, YES, &insErr)) {
                if (outErr) *outErr = [NSString stringWithFormat:@"entity_revision (%@) 挿入失敗: %@", label, insErr];
                return NO;
            }
            if (sqlite3_changes(db) > 0) {
                insertedCount++;
            }
        }
        [logger log:@"[DB] entity_revision (%@ old=%lld -> new=%lld): %lu rows inserted (candidates=%lu)",
         label, oldPID, newPID, (unsigned long)insertedCount, (unsigned long)rows.count];
    }
    return YES;
}

static BOOL MIExecuteFinalFixupUpdate(sqlite3 *db,
                                      MITableSchema *table,
                                      NSString *whereColName,
                                      int64_t keyPID,
                                      NSArray<NSDictionary *> *assignments,
                                      int *outChanges,
                                      NSString **outErr) {
    if (!table || !whereColName.length || !assignments.count) {
        if (outChanges) *outChanges = 0;
        return YES;
    }

    NSMutableArray<NSString *> *setClauses = [NSMutableArray array];
    NSMutableArray<MIDBValue *> *bindValues = [NSMutableArray array];
    for (NSDictionary *entry in assignments) {
        NSString *colName = [entry objectForKey:@"col"];
        MIDBValue *val = [entry objectForKey:@"val"];
        MIColumnInfo *ci = [table columnNamedInsensitive:colName];
        if (!ci || !val) continue;
        [setClauses addObject:[NSString stringWithFormat:@"%@ = ?", MIQuoteIdent(ci.name)]];
        [bindValues addObject:val];
    }

    if (!setClauses.count) {
        if (outChanges) *outChanges = 0;
        return YES;
    }

    NSString *sql = [NSString stringWithFormat:@"UPDATE %@ SET %@ WHERE %@ = ?;",
                     MIQuoteIdent(table.name),
                     [setClauses componentsJoinedByString:@", "],
                     MIQuoteIdent(whereColName)];
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) != SQLITE_OK) {
        if (outErr) *outErr = [NSString stringWithFormat:@"final fixup prepare失敗 (%@): %s", table.name, sqlite3_errmsg(db)];
        return NO;
    }

    int idx = 1;
    for (MIDBValue *v in bindValues) {
        [v bindToStatement:stmt index:idx++];
    }
    sqlite3_bind_int64(stmt, idx, keyPID);

    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    if (rc != SQLITE_DONE) {
        if (outErr) *outErr = [NSString stringWithFormat:@"final fixup step失敗 (%@): rc=%d %s", table.name, rc, sqlite3_errmsg(db)];
        return NO;
    }

    if (outChanges) *outChanges = sqlite3_changes(db);
    return YES;
}

static NSString *MIGenerateArtworkTokenMimicking(NSString *templateToken, sqlite3 *db, MITableSchema *artworkTable) {
    BOOL uuidStyle = (templateToken.length >= 30 && [templateToken rangeOfString:@"-"].location != NSNotFound);
    BOOL lowerHex = (templateToken.length > 0 && [templateToken isEqualToString:templateToken.lowercaseString]);
    const char *hexChars = lowerHex ? "0123456789abcdef" : "0123456789ABCDEF";
    MIColumnInfo *tokCol = [artworkTable columnNamedInsensitive:@"artwork_token"];

    for (int attempt = 0; attempt < 16; attempt++) {
        uint8_t rnd[16];
        for (int i = 0; i < 16; i += 4) {
            uint32_t v = (uint32_t)MIRandomPositiveInt64();
            rnd[i] = (uint8_t)(v & 0xFF);
            rnd[i + 1] = (uint8_t)((v >> 8) & 0xFF);
            rnd[i + 2] = (uint8_t)((v >> 16) & 0xFF);
            rnd[i + 3] = (uint8_t)((v >> 24) & 0xFF);
        }
        NSMutableString *cand = [NSMutableString string];
        if (uuidStyle) {
            rnd[6] = (uint8_t)((rnd[6] & 0x0F) | 0x40);
            rnd[8] = (uint8_t)((rnd[8] & 0x3F) | 0x80);
            for (int i = 0; i < 16; i++) {
                if (i == 4 || i == 6 || i == 8 || i == 10) [cand appendString:@"-"];
                [cand appendFormat:@"%c%c", hexChars[(rnd[i] >> 4) & 0xF], hexChars[rnd[i] & 0xF]];
            }
        } else {
            for (int i = 0; i < 12; i++) {
                [cand appendFormat:@"%c%c", hexChars[(rnd[i] >> 4) & 0xF], hexChars[rnd[i] & 0xF]];
            }
        }

        if (!tokCol) return cand;
        NSString *chkSQL = [NSString stringWithFormat:@"SELECT 1 FROM %@ WHERE %@ = ? LIMIT 1;",
                            MIQuoteIdent(artworkTable.name), MIQuoteIdent(tokCol.name)];
        sqlite3_stmt *stmt = NULL;
        BOOL exists = NO;
        if (sqlite3_prepare_v2(db, chkSQL.UTF8String, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_text(stmt, 1, cand.UTF8String, -1, SQLITE_TRANSIENT);
            exists = (sqlite3_step(stmt) == SQLITE_ROW);
            sqlite3_finalize(stmt);
        }
        if (!exists) return cand;
    }
    return [NSString stringWithFormat:@"MI%lld", (long long)MIRandomPositiveInt64()];
}

static NSArray<NSMutableDictionary<NSString *, MIDBValue *> *> *MIFetchRowsWherePID(sqlite3 *db,
                                                                                     MITableSchema *table,
                                                                                     NSString *colName,
                                                                                     int64_t pidVal,
                                                                                     NSString * _Nullable orderClause) {
    NSMutableArray *rows = [NSMutableArray array];
    if (!table || !colName.length) return rows;
    MIColumnInfo *col = [table columnNamedInsensitive:colName];
    if (!col) return rows;
    NSString *sql = orderClause.length
        ? [NSString stringWithFormat:@"SELECT * FROM %@ WHERE %@ = ? ORDER BY %@;", MIQuoteIdent(table.name), MIQuoteIdent(col.name), orderClause]
        : [NSString stringWithFormat:@"SELECT * FROM %@ WHERE %@ = ?;", MIQuoteIdent(table.name), MIQuoteIdent(col.name)];
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) == SQLITE_OK) {
        sqlite3_bind_int64(stmt, 1, pidVal);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [rows addObject:MIRowDictionaryFromStmt(stmt, table.columns)];
        }
        sqlite3_finalize(stmt);
    }
    return rows;
}

static NSArray<NSMutableDictionary<NSString *, MIDBValue *> *> *MIFetchArtworkRowsForToken(sqlite3 *db,
                                                                                           MITableSchema *artTable,
                                                                                           NSString *token) {
    NSMutableArray *rows = [NSMutableArray array];
    if (!artTable || !token.length) return rows;
    MIColumnInfo *tokCol = [artTable columnNamedInsensitive:@"artwork_token"];
    if (!tokCol) return rows;
    NSString *sql = [NSString stringWithFormat:@"SELECT * FROM %@ WHERE %@ = ?;",
                     MIQuoteIdent(artTable.name), MIQuoteIdent(tokCol.name)];
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) == SQLITE_OK) {
        sqlite3_bind_text(stmt, 1, token.UTF8String, -1, SQLITE_TRANSIENT);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [rows addObject:MIRowDictionaryFromStmt(stmt, artTable.columns)];
        }
        sqlite3_finalize(stmt);
    }
    return rows;
}

static BOOL MIDeleteRowsMatchingValues(sqlite3 *db,
                                       MITableSchema *table,
                                       NSDictionary<NSString *, MIDBValue *> *row,
                                       NSArray<NSString *> *colNames,
                                       NSString **outErr) {
    if (!table || !row || !colNames.count) return YES;
    NSMutableArray<NSString *> *whereParts = [NSMutableArray array];
    NSMutableArray<MIDBValue *> *binds = [NSMutableArray array];
    for (NSString *cname in colNames) {
        MIColumnInfo *ci = [table columnNamedInsensitive:cname];
        MIDBValue *v = [row objectForKey:cname.lowercaseString];
        if (!ci || !v || v.storageType == SQLITE_NULL) continue;
        [whereParts addObject:[NSString stringWithFormat:@"%@ = ?", MIQuoteIdent(ci.name)]];
        [binds addObject:v];
    }
    if (!whereParts.count) return YES;
    NSString *sql = [NSString stringWithFormat:@"DELETE FROM %@ WHERE %@;",
                     MIQuoteIdent(table.name), [whereParts componentsJoinedByString:@" AND "]];
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) != SQLITE_OK) {
        if (outErr) *outErr = [NSString stringWithFormat:@"DELETE prepare失敗 (%@): %s", table.name, sqlite3_errmsg(db)];
        return NO;
    }
    for (NSUInteger i = 0; i < binds.count; i++) {
        [[binds objectAtIndex:i] bindToStatement:stmt index:(int)(i + 1)];
    }
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    if (rc != SQLITE_DONE) {
        if (outErr) *outErr = [NSString stringWithFormat:@"DELETE step失敗 (%@): rc=%d %s", table.name, rc, sqlite3_errmsg(db)];
        return NO;
    }
    return YES;
}

static BOOL MIWriteArtworkBytesExclusively(NSData *jpegData,
                                           NSString *destPath,
                                           MIDBPathGrantBlock grantBlock,
                                           NSString **outErr) {
    NSString *parentDir = [destPath stringByDeletingLastPathComponent];
    if (grantBlock && parentDir.length && access(parentDir.fileSystemRepresentation, W_OK) != 0) {
        grantBlock(parentDir, NULL);
    }
    int fd = open(destPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL, 0644);
    if (fd < 0) {
        if (outErr) *outErr = [NSString stringWithFormat:@"アートワークファイル作成失敗: %s", strerror(errno)];
        return NO;
    }
    const uint8_t *bytes = (const uint8_t *)jpegData.bytes;
    NSUInteger remaining = jpegData.length;
    NSUInteger offset = 0;
    while (remaining > 0) {
        ssize_t w = write(fd, bytes + offset, remaining);
        if (w <= 0) {
            if (w < 0 && errno == EINTR) continue;
            int e = (w < 0) ? errno : EIO;
            close(fd);
            unlink(destPath.fileSystemRepresentation);
            if (outErr) *outErr = [NSString stringWithFormat:@"アートワーク書込失敗: %s", strerror(e)];
            return NO;
        }
        offset += (NSUInteger)w;
        remaining -= (NSUInteger)w;
    }
    fsync(fd);
    close(fd);
    if (parentDir.length) {
        int dfd = open(parentDir.fileSystemRepresentation, O_RDONLY);
        if (dfd >= 0) {
            fsync(dfd);
            close(dfd);
        }
    }
    return YES;
}

static BOOL MIUpsertArtworkTokensForEntity(sqlite3 *db,
                                           MITableSchema *artTokenTable,
                                           MITableSchema * _Nullable bestArtTable,
                                           NSArray<NSMutableDictionary<NSString *, MIDBValue *> *> *tmplTokenRows,
                                           NSArray<NSMutableDictionary<NSString *, MIDBValue *> *> *tmplBestRows,
                                           int64_t targetEntityPID,
                                           int64_t fallbackEntityType,
                                           NSMutableDictionary<NSString *, MIDBValue *> *resolvedArtRow,
                                           NSString *freshToken,
                                           NSString **outErr) {
    NSArray<NSMutableDictionary<NSString *, MIDBValue *> *> *tokenSources = tmplTokenRows;
    if (!tokenSources.count) {
        NSMutableDictionary<NSString *, MIDBValue *> *synth = [NSMutableDictionary dictionary];
        [synth setObject:[MIDBValue intValue:fallbackEntityType] forKey:@"entity_type"];
        [synth setObject:([resolvedArtRow objectForKey:@"artwork_source_type"] ?: [MIDBValue intValue:0]) forKey:@"artwork_source_type"];
        [synth setObject:([resolvedArtRow objectForKey:@"artwork_type"] ?: [MIDBValue intValue:1]) forKey:@"artwork_type"];
        [synth setObject:([resolvedArtRow objectForKey:@"artwork_variant_type"] ?: [MIDBValue intValue:0]) forKey:@"artwork_variant_type"];
        tokenSources = @[ synth ];
    }

    for (NSDictionary<NSString *, MIDBValue *> *src in tokenSources) {
        NSMutableDictionary<NSString *, MIDBValue *> *row = [src mutableCopy];
        for (MIColumnInfo *ci in artTokenTable.columns) {
            NSString *ln = ci.lowerName;
            if ([ln isEqualToString:@"entity_pid"]) {
                [row setObject:[MIDBValue intValue:targetEntityPID] forKey:ln];
            } else if ([ln isEqualToString:@"artwork_token"]) {
                [row setObject:[MIDBValue textValue:freshToken] forKey:ln];
            } else if ([ln isEqualToString:@"entity_type"]) {
                if (![row objectForKey:ln]) {
                    [row setObject:[MIDBValue intValue:fallbackEntityType] forKey:ln];
                }
            } else if ([ln isEqualToString:@"artwork_source_type"] ||
                       [ln isEqualToString:@"artwork_type"] ||
                       [ln isEqualToString:@"artwork_variant_type"]) {
                if (![row objectForKey:ln]) {
                    MIDBValue *artV = [resolvedArtRow objectForKey:ln];
                    [row setObject:(artV ?: [MIDBValue intValue:([ln isEqualToString:@"artwork_type"] ? 1 : 0)]) forKey:ln];
                }
            } else if ([ln rangeOfString:@"_color"].location != NSNotFound) {
                [row setObject:(ci.notNull ? [MIDBValue textValue:@""] : [MIDBValue nullValue]) forKey:ln];
            } else if ([ln hasPrefix:@"gradient_size_"]) {
                [row setObject:[MIDBValue doubleValue:-1.0] forKey:ln];
            }
        }
        if (!MIDeleteRowsMatchingValues(db, artTokenTable, row,
                                        @[ @"artwork_source_type", @"artwork_type", @"entity_pid", @"entity_type", @"artwork_variant_type" ],
                                        outErr)) {
            return NO;
        }
        if (!MIInsertRowIntoTable(db, artTokenTable, row, NO, outErr)) {
            return NO;
        }
    }

    if (bestArtTable) {
        NSArray<NSMutableDictionary<NSString *, MIDBValue *> *> *bestSources = tmplBestRows;
        if (!bestSources.count) {
            NSMutableArray *synthed = [NSMutableArray array];
            for (NSDictionary<NSString *, MIDBValue *> *src in tokenSources) {
                NSMutableDictionary *b = [NSMutableDictionary dictionary];
                [b setObject:([src objectForKey:@"entity_type"] ?: [MIDBValue intValue:fallbackEntityType]) forKey:@"entity_type"];
                [b setObject:([src objectForKey:@"artwork_type"] ?: [MIDBValue intValue:1]) forKey:@"artwork_type"];
                [b setObject:([src objectForKey:@"artwork_variant_type"] ?: [MIDBValue intValue:0]) forKey:@"artwork_variant_type"];
                [synthed addObject:b];
            }
            bestSources = synthed;
        }
        for (NSDictionary<NSString *, MIDBValue *> *bsrc in bestSources) {
            NSMutableDictionary<NSString *, MIDBValue *> *brow = [bsrc mutableCopy];
            for (MIColumnInfo *ci in bestArtTable.columns) {
                NSString *ln = ci.lowerName;
                if ([ln isEqualToString:@"entity_pid"]) {
                    [brow setObject:[MIDBValue intValue:targetEntityPID] forKey:ln];
                } else if ([ln isEqualToString:@"available_artwork_token"]) {
                    [brow setObject:[MIDBValue textValue:freshToken] forKey:ln];
                } else if ([ln isEqualToString:@"fetchable_artwork_token"]) {
                    [brow setObject:(ci.notNull ? [MIDBValue textValue:@""] : [MIDBValue nullValue]) forKey:ln];
                } else if ([ln isEqualToString:@"fetchable_artwork_source_type"]) {
                    [brow setObject:[MIDBValue intValue:0] forKey:ln];
                } else if ([ln isEqualToString:@"entity_type"]) {
                    if (![brow objectForKey:ln]) [brow setObject:[MIDBValue intValue:fallbackEntityType] forKey:ln];
                } else if ([ln isEqualToString:@"artwork_type"]) {
                    if (![brow objectForKey:ln]) [brow setObject:[MIDBValue intValue:1] forKey:ln];
                } else if ([ln isEqualToString:@"artwork_variant_type"]) {
                    if (![brow objectForKey:ln]) [brow setObject:[MIDBValue intValue:0] forKey:ln];
                }
            }
            if (!MIDeleteRowsMatchingValues(db, bestArtTable, brow,
                                            @[ @"entity_pid", @"entity_type", @"artwork_type", @"artwork_variant_type" ],
                                            outErr)) {
                return NO;
            }
            if (!MIInsertRowIntoTable(db, bestArtTable, brow, NO, outErr)) {
                return NO;
            }
        }
    }
    return YES;
}

static void MIRegisterArtworkBestEffort(sqlite3 *db,
                                        NSArray<MITableSchema *> *tables,
                                        NSString *mediaRoot,
                                        MIDBPathGrantBlock grantBlock,
                                        NSData *artworkJPEGData,
                                        int64_t templateItemPID,
                                        int64_t templateAlbumPID,
                                        int64_t newItemPID,
                                        int64_t finalAlbumPID,
                                        BOOL albumReused,
                                        MILogger *logger,
                                        NSMutableArray<NSString *> *warnings,
                                        NSString **outWrittenPath,
                                        BOOL *outRegistered) {
    if (outWrittenPath) *outWrittenPath = nil;
    if (outRegistered) *outRegistered = NO;
    if (!artworkJPEGData.length) return;

    MITableSchema *artTable = MIFindTableIn(tables, @[ @"artwork" ]);
    MITableSchema *artTokenTable = MIFindTableIn(tables, @[ @"artwork_token" ]);
    MITableSchema *bestArtTable = MIFindTableIn(tables, @[ @"best_artwork_token" ]);
    if (!artTable || !artTokenTable) {
        [logger log:@"[Artwork] スキップ (artwork / artwork_token テーブルなし)"];
        return;
    }

    NSArray *tmplItemTokens = MIFetchRowsWherePID(db, artTokenTable, @"entity_pid", templateItemPID, nil);
    NSArray *tmplAlbumTokens = (templateAlbumPID > 0) ? MIFetchRowsWherePID(db, artTokenTable, @"entity_pid", templateAlbumPID, nil) : @[];
    NSArray *tmplItemBest = bestArtTable ? MIFetchRowsWherePID(db, bestArtTable, @"entity_pid", templateItemPID, nil) : @[];
    NSArray *tmplAlbumBest = (bestArtTable && templateAlbumPID > 0) ? MIFetchRowsWherePID(db, bestArtTable, @"entity_pid", templateAlbumPID, nil) : @[];

    if (!tmplItemTokens.count && !tmplAlbumTokens.count) {
        [logger log:@"[Artwork] スキップ (テンプレート artwork_token 行なし)"];
        return;
    }

    NSMutableArray<NSString *> *candTokens = [NSMutableArray array];
    for (NSDictionary *r in tmplItemTokens) {
        NSString *t = [[r objectForKey:@"artwork_token"] textVal];
        if (t.length && ![candTokens containsObject:t]) [candTokens addObject:t];
    }
    for (NSDictionary *r in tmplAlbumTokens) {
        NSString *t = [[r objectForKey:@"artwork_token"] textVal];
        if (t.length && ![candTokens containsObject:t]) [candTokens addObject:t];
    }
    for (NSDictionary *r in tmplItemBest) {
        NSString *t = [[r objectForKey:@"available_artwork_token"] textVal];
        if (t.length && ![candTokens containsObject:t]) [candTokens addObject:t];
    }

    NSArray<NSString *> *candidateRoots = @[
        mediaRoot,
        [[mediaRoot stringByAppendingPathComponent:@"iTunes_Control"] stringByAppendingPathComponent:@"iTunes"],
        [mediaRoot stringByAppendingPathComponent:@"Music"],
        [mediaRoot stringByAppendingPathComponent:@"iTunes_Control"]
    ];

    NSMutableDictionary<NSString *, MIDBValue *> *matchedArtRow = nil;
    NSString *matchedToken = nil;
    NSString *matchedRelPath = nil;
    NSString *resolvedFullPath = nil;

    for (NSString *tok in candTokens) {
        NSArray *artRows = MIFetchArtworkRowsForToken(db, artTable, tok);
        for (NSMutableDictionary *ar in artRows) {
            NSString *rel = [[ar objectForKey:@"relative_path"] textVal] ?: @"";
            if (!rel.length) continue;
            NSString *trimmedRel = rel;
            while ([trimmedRel hasPrefix:@"/"]) trimmedRel = [trimmedRel substringFromIndex:1];
            for (NSString *root in candidateRoots) {
                if (!root.length) continue;
                NSString *candPath = [root stringByAppendingPathComponent:trimmedRel];
                struct stat st;
                if (stat(candPath.fileSystemRepresentation, &st) != 0 && (errno == EACCES || errno == EPERM) && grantBlock) {
                    grantBlock([candPath stringByDeletingLastPathComponent], NULL);
                }
                if (stat(candPath.fileSystemRepresentation, &st) == 0 && (S_ISREG(st.st_mode) || S_ISDIR(st.st_mode))) {
                    matchedArtRow = ar;
                    matchedToken = tok;
                    matchedRelPath = trimmedRel;
                    resolvedFullPath = candPath;
                    break;
                }
            }
            if (resolvedFullPath) break;
        }
        if (resolvedFullPath) break;
    }

    if (!resolvedFullPath || !matchedArtRow) {
        [logger log:@"[Artwork] スキップ (テンプレート artwork 実体パスを解決できませんでした; 候補数=%lu)", (unsigned long)candTokens.count];
        return;
    }

    NSString *artDir = [resolvedFullPath stringByDeletingLastPathComponent];
    NSString *relDir = [matchedRelPath stringByDeletingLastPathComponent];
    NSString *tmplExt = [[matchedRelPath lastPathComponent] pathExtension];
    NSString *freshToken = MIGenerateArtworkTokenMimicking(matchedToken, db, artTable);
    NSString *newFilename = tmplExt.length ? [NSString stringWithFormat:@"%@.jpg", freshToken] : freshToken;
    NSString *newRelPath = relDir.length ? [relDir stringByAppendingPathComponent:newFilename] : newFilename;
    NSString *destPath = [artDir stringByAppendingPathComponent:newFilename];

    NSString *writeErr = nil;
    if (!MIWriteArtworkBytesExclusively(artworkJPEGData, destPath, grantBlock, &writeErr)) {
        NSString *w = [NSString stringWithFormat:@"アートワーク書込スキップ: %@", writeErr ?: @"unknown"];
        [warnings addObject:w];
        [logger log:@"[Artwork][警告] %@", w];
        return;
    }

    NSString *spErr = nil;
    if (!MIExecSQL(db, @"SAVEPOINT artwork_best_effort;", &spErr)) {
        unlink(destPath.fileSystemRepresentation);
        NSString *w = [NSString stringWithFormat:@"Artwork SAVEPOINT作成失敗: %@", spErr];
        [warnings addObject:w];
        [logger log:@"[Artwork][警告] %@", w];
        return;
    }

    NSString *artErr = nil;
    BOOL ok = YES;

    // 1. Insert artwork row
    NSMutableDictionary<NSString *, MIDBValue *> *newArtRow = [matchedArtRow mutableCopy];
    for (MIColumnInfo *ci in artTable.columns) {
        NSString *ln = ci.lowerName;
        if ([ln isEqualToString:@"artwork_token"]) {
            [newArtRow setObject:[MIDBValue textValue:freshToken] forKey:ln];
        } else if ([ln isEqualToString:@"relative_path"]) {
            [newArtRow setObject:[MIDBValue textValue:newRelPath] forKey:ln];
        } else if ([ln isEqualToString:@"interest_data"]) {
            [newArtRow setObject:(ci.notNull ? [MIDBValue blobValue:[NSData data]] : [MIDBValue nullValue]) forKey:ln];
        }
    }
    if (!MIDeleteRowsMatchingValues(db, artTable, newArtRow, @[ @"artwork_token", @"artwork_source_type", @"artwork_variant_type" ], &artErr) ||
        !MIInsertRowIntoTable(db, artTable, newArtRow, NO, &artErr)) {
        ok = NO;
    }

    // 2. Insert artwork_token & best_artwork_token for newItemPID
    if (ok && !MIUpsertArtworkTokensForEntity(db, artTokenTable, bestArtTable,
                                              tmplItemTokens, tmplItemBest,
                                              newItemPID, 1, matchedArtRow, freshToken, &artErr)) {
        ok = NO;
    }

    // 3. Insert artwork_token & best_artwork_token for album (skip if reused album already has artwork)
    if (ok && finalAlbumPID > 0) {
        BOOL albumAlreadyHasArtwork = NO;
        if (albumReused) {
            MIColumnInfo *epCol = [artTokenTable columnNamedInsensitive:@"entity_pid"];
            if (epCol) {
                NSString *chkAlbumSQL = [NSString stringWithFormat:@"SELECT COUNT(*) FROM %@ WHERE %@ = ?;",
                                         MIQuoteIdent(artTokenTable.name), MIQuoteIdent(epCol.name)];
                sqlite3_stmt *cs = NULL;
                if (sqlite3_prepare_v2(db, chkAlbumSQL.UTF8String, -1, &cs, NULL) == SQLITE_OK) {
                    sqlite3_bind_int64(cs, 1, finalAlbumPID);
                    if (sqlite3_step(cs) == SQLITE_ROW && sqlite3_column_int64(cs, 0) > 0) {
                        albumAlreadyHasArtwork = YES;
                    }
                    sqlite3_finalize(cs);
                }
            }
        }
        if (albumAlreadyHasArtwork) {
            [logger log:@"[Artwork] 再利用アルバム(pid=%lld)は既存アートワークありのためスキップ", finalAlbumPID];
        } else {
            NSInteger albumFallbackType = tmplAlbumTokens.count ? [[[tmplAlbumTokens firstObject] objectForKey:@"entity_type"] intVal] : 4;
            if (!MIUpsertArtworkTokensForEntity(db, artTokenTable, bestArtTable,
                                                tmplAlbumTokens, tmplAlbumBest,
                                                finalAlbumPID, albumFallbackType, matchedArtRow, freshToken, &artErr)) {
                ok = NO;
            }
        }
    }

    if (ok) {
        MIExecSQL(db, @"RELEASE SAVEPOINT artwork_best_effort;", NULL);
        if (outWrittenPath) *outWrittenPath = destPath;
        if (outRegistered) *outRegistered = YES;
        [logger log:@"[Artwork] 登録完了: token=%@ relPath=\"%@\" file=%@", freshToken, newRelPath, destPath];
    } else {
        MIExecSQL(db, @"ROLLBACK TO SAVEPOINT artwork_best_effort;", NULL);
        MIExecSQL(db, @"RELEASE SAVEPOINT artwork_best_effort;", NULL);
        unlink(destPath.fileSystemRepresentation);
        NSString *w = [NSString stringWithFormat:@"アートワークDB登録失敗のためロールバック(楽曲登録は継続): %@", artErr ?: @"unknown"];
        [warnings addObject:w];
        [logger log:@"[Artwork][警告] %@", w];
    }
}

+ (MIDBInsertResult *)insertTrackWithMetadata:(MITrackMetadata *)metadata
                                 databasePath:(NSString *)dbPath
                               targetLocation:(NSString *)targetLocation
                     preferredTemplateItemPID:(int64_t)preferredTemplateItemPID
                         usedFallbackLocation:(BOOL)usedFallbackLocation
                        forceFailBeforeCommit:(BOOL)forceFailBeforeCommit
                                       logger:(MILogger *)logger {
    return [self insertTrackWithMetadata:metadata
                            databasePath:dbPath
                          targetLocation:targetLocation
                preferredTemplateItemPID:preferredTemplateItemPID
                    usedFallbackLocation:usedFallbackLocation
                               mediaRoot:nil
                              grantBlock:nil
                   forceFailBeforeCommit:forceFailBeforeCommit
                                  logger:logger];
}

+ (MIDBInsertResult *)insertTrackWithMetadata:(MITrackMetadata *)metadata
                                 databasePath:(NSString *)dbPath
                               targetLocation:(NSString *)targetLocation
                     preferredTemplateItemPID:(int64_t)preferredTemplateItemPID
                         usedFallbackLocation:(BOOL)usedFallbackLocation
                                    mediaRoot:(NSString *)mediaRoot
                                   grantBlock:(MIDBPathGrantBlock)grantBlock
                        forceFailBeforeCommit:(BOOL)forceFailBeforeCommit
                                       logger:(MILogger *)logger {
    MIDBInsertResult *res = [[MIDBInsertResult alloc] init];
    NSMutableArray<NSString *> *warnings = [NSMutableArray array];
    NSMutableArray<NSString *> *skippedTables = [NSMutableArray array];
    NSMutableArray<NSString *> *untouchedTables = [NSMutableArray array];
    res.warnings = warnings;
    res.skippedTables = skippedTables;
    res.untouchedTables = untouchedTables;

    if (!targetLocation.length) {
        res.errorMessage = @"targetLocationが空です";
        return res;
    }

    sqlite3 *db = NULL;
    int rc = sqlite3_open_v2(dbPath.fileSystemRepresentation, &db, SQLITE_OPEN_READWRITE, NULL);
    if (rc != SQLITE_OK || !db) {
        res.errorMessage = [NSString stringWithFormat:@"DB RWオープン失敗 (rc=%d): %s", rc, db ? sqlite3_errmsg(db) : "alloc"];
        [logger log:@"[DB][エラー] %@", res.errorMessage];
        if (db) sqlite3_close(db);
        return res;
    }

    sqlite3_busy_timeout(db, 5000);

    NSString *sqlErr = nil;
    if (!MIExecSQL(db, @"BEGIN IMMEDIATE;", &sqlErr)) {
        res.errorMessage = [NSString stringWithFormat:@"BEGIN IMMEDIATE失敗: %@", sqlErr];
        [logger log:@"[DB][エラー] %@", res.errorMessage];
        sqlite3_close(db);
        return res;
    }

    __block NSString *writtenArtworkPath = nil;
    MIDBInsertResult *(^failAndRollback)(NSString *msg) = ^MIDBInsertResult *(NSString *msg) {
        res.succeeded = NO;
        res.artworkRegistered = NO;
        res.artworkFilePath = nil;
        res.errorMessage = msg;
        [logger log:@"[DB][エラー] %@ -> ROLLBACK実行", msg];
        NSString *rbErr = nil;
        if (!MIExecSQL(db, @"ROLLBACK;", &rbErr)) {
            [logger log:@"[DB][警告] ROLLBACK失敗: %@", rbErr];
        }
        sqlite3_close(db);
        if (writtenArtworkPath.length) {
            unlink(writtenArtworkPath.fileSystemRepresentation);
            writtenArtworkPath = nil;
        }
        return res;
    };

    NSError *introErr = nil;
    NSArray<MITableSchema *> *tables = MIIntrospectDatabase(db, NO, &introErr);
    if (!tables) {
        return failAndRollback(introErr.localizedDescription ?: @"スキーマ解析失敗");
    }
    [logger log:@"[DB] スキーマ解析完了: %lu テーブル", (unsigned long)tables.count];
    for (MITableSchema *t in tables) {
        [logger log:@"[DB]  table %@ (%lu cols%s)", t.name, (unsigned long)t.columns.count, t.isVirtual ? ", VIRTUAL" : ""];
    }

    // Log sqlite_master trigger names and full SQL once at import start
    {
        sqlite3_stmt *trgStmt = NULL;
        if (sqlite3_prepare_v2(db, "SELECT name, tbl_name, COALESCE(sql, '') FROM sqlite_master WHERE type = 'trigger' ORDER BY tbl_name, name;", -1, &trgStmt, NULL) == SQLITE_OK) {
            NSMutableArray<NSString *> *trgNames = [NSMutableArray array];
            NSMutableArray<NSString *> *trgSQLs = [NSMutableArray array];
            while (sqlite3_step(trgStmt) == SQLITE_ROW) {
                const char *nm = (const char *)sqlite3_column_text(trgStmt, 0);
                const char *tb = (const char *)sqlite3_column_text(trgStmt, 1);
                const char *sq = (const char *)sqlite3_column_text(trgStmt, 2);
                NSString *sName = nm ? [NSString stringWithUTF8String:nm] : @"?";
                NSString *sTbl = tb ? [NSString stringWithUTF8String:tb] : @"?";
                NSString *sSql = sq ? [NSString stringWithUTF8String:sq] : @"";
                [trgNames addObject:[NSString stringWithFormat:@"%@(%@)", sName, sTbl]];
                [trgSQLs addObject:[NSString stringWithFormat:@"%@ on %@: %@", sName, sTbl, sSql]];
            }
            sqlite3_finalize(trgStmt);
            [logger log:@"[DB] triggers (%lu): %@", (unsigned long)trgNames.count,
             trgNames.count ? [trgNames componentsJoinedByString:@", "] : @"none"];
            for (NSString *sqlLine in trgSQLs) {
                [logger log:@"[DB][TriggerSQL] %@", sqlLine];
            }
        }
    }

    NSError *tmplErr = nil;
    MISelectedTemplate *tmpl = MISelectBestTemplateInDatabase(db, tables, preferredTemplateItemPID, logger, &tmplErr);
    if (!tmpl) {
        return failAndRollback(tmplErr.localizedDescription ?: @"テンプレート選択失敗");
    }

    MITableSchema *itemTable = MIFindTableIn(tables, @[ @"item", @"items" ]);
    MITableSchema *extraTable = MIFindTableIn(tables, @[ @"item_extra" ]);
    MITableSchema *stateTablePre = MIFindTableIn(tables, @[ @"item_state" ]);
    MITableSchema *revTablePre = MIFindTableIn(tables, @[ @"entity_revision" ]);
    MIColumnInfo *itemPK = [itemTable primaryKeyColumn] ?: [itemTable firstColumnMatchingAny:@[ @"item_pid", @"pid", @"id" ]];
    MIColumnInfo *extraPK = [extraTable primaryKeyColumn] ?: [extraTable firstColumnMatchingAny:@[ @"item_pid", @"pid", @"id" ]];
    MIColumnInfo *extraTitleCol = [extraTable firstColumnMatchingAny:@[ @"title", @"name" ]];
    MIColumnInfo *extraLocCol = [extraTable firstColumnMatchingAny:@[ @"location", @"relative_path", @"path" ]];

    int64_t templateItemPID = tmpl.itemPID;
    int64_t newItemPID = MIGenerateMimickedPIDForTable(db, itemTable.name, itemPK.name, revTablePre, stateTablePre);

    NSMutableDictionary<NSString *, MIDBValue *> *bestItemRow = tmpl.itemRow;
    NSMutableDictionary<NSString *, MIDBValue *> *bestExtraRow = tmpl.extraRow;
    MIDateUnit dateUnit = MIDetectDateUnitFromRow(bestItemRow, bestExtraRow);

    // Metadata normalization + 0.1.3 Japanese fallbacks for empty artist/album
    NSString *fnStem = [targetLocation.lastPathComponent stringByDeletingPathExtension];
    NSString *trimmedTitle = MISortString(metadata.title ?: @"");
    NSString *newTitle = trimmedTitle.length ? trimmedTitle : (fnStem.length ? fnStem : @"Untitled");

    NSString *trimmedArtist = MISortString(metadata.artist ?: @"");
    NSString *newArtist = trimmedArtist.length ? trimmedArtist : @"不明なアーティスト";

    NSString *trimmedAlbumArtist = MISortString(metadata.albumArtist ?: @"");
    NSString *newAlbumArtist = trimmedAlbumArtist.length ? trimmedAlbumArtist : newArtist;

    NSString *trimmedAlbum = MISortString(metadata.album ?: @"");
    NSString *newAlbum = trimmedAlbum.length ? trimmedAlbum : @"不明なアルバム";

    NSString *newGenre = MISortString(metadata.genre ?: @"");
    NSString *newComposer = MISortString(metadata.composer ?: @"");

    NSMutableDictionary<NSString *, NSNumber *> *colPidMap = [NSMutableDictionary dictionary];
    NSMutableArray<NSDictionary *> *createdEntitiesForRevision = [NSMutableArray array];
    NSMutableSet<NSString *> *handledTablesLower = [NSMutableSet setWithObjects:itemTable.lowerName, extraTable.lowerName, nil];

    NSArray<NSDictionary *> *entitySpecs = @[
        @{ @"kind": @"item_artist",
           @"tables": @[ @"item_artist", @"artist", @"artists" ],
           @"fks": @[ @"item_artist_pid", @"artist_pid" ],
           @"nameCols": @[ @"item_artist", @"artist", @"name", @"title" ],
           @"sortCols": @[ @"sort_item_artist", @"sort_artist", @"sort_name" ],
           @"value": newArtist,
           @"allowZeroIfEmpty": @(NO) },
        @{ @"kind": @"album_artist",
           @"tables": @[ @"album_artist", @"album_artists" ],
           @"fks": @[ @"album_artist_pid", @"album_artist_id" ],
           @"nameCols": @[ @"album_artist", @"artist", @"name", @"title" ],
           @"sortCols": @[ @"sort_album_artist", @"sort_artist", @"sort_name" ],
           @"value": newAlbumArtist,
           @"allowZeroIfEmpty": @(NO) },
        @{ @"kind": @"album",
           @"tables": @[ @"album", @"albums" ],
           @"fks": @[ @"album_pid", @"album_id" ],
           @"nameCols": @[ @"album", @"title", @"name" ],
           @"sortCols": @[ @"sort_album", @"sort_title", @"sort_name" ],
           @"value": newAlbum,
           @"allowZeroIfEmpty": @(NO) },
        @{ @"kind": @"genre",
           @"tables": @[ @"genre", @"genres" ],
           @"fks": @[ @"genre_id", @"genre_pid" ],
           @"nameCols": @[ @"genre", @"name", @"title" ],
           @"sortCols": @[ @"sort_genre", @"sort_name" ],
           @"value": newGenre,
           @"allowZeroIfEmpty": @(YES) },
        @{ @"kind": @"composer",
           @"tables": @[ @"composer", @"composers" ],
           @"fks": @[ @"composer_pid", @"composer_id" ],
           @"nameCols": @[ @"composer", @"name", @"title" ],
           @"sortCols": @[ @"sort_composer", @"sort_name" ],
           @"value": newComposer,
           @"allowZeroIfEmpty": @(YES) }
    ];

    NSMutableDictionary<NSString *, NSString *> *templateEntityNames = [NSMutableDictionary dictionary];
    BOOL createdNewAlbum = NO;
    MITableSchema *reusedArtistTable = nil;
    NSString *reusedArtistPKCol = nil;
    int64_t reusedArtistPID = 0;

    for (NSDictionary *spec in entitySpecs) {
        NSString *kind = [spec objectForKey:@"kind"];
        MITableSchema *relTable = MIFindTableIn(tables, [spec objectForKey:@"tables"]);
        MIColumnInfo *fkCol = [itemTable firstColumnMatchingAny:[spec objectForKey:@"fks"]];
        if (!relTable || !fkCol) {
            [logger log:@"[DB] %@ スキップ (テーブルまたはFKカラムなし)", kind];
            continue;
        }
        [handledTablesLower addObject:relTable.lowerName];

        NSString *targetVal = [spec objectForKey:@"value"] ?: @"";
        BOOL allowZero = [[spec objectForKey:@"allowZeroIfEmpty"] boolValue];
        if (allowZero && !targetVal.length) {
            for (NSString *alias in [spec objectForKey:@"fks"]) {
                [colPidMap setObject:@(0) forKey:alias.lowercaseString];
            }
            [logger log:@"[DB] %@ 未指定のため pid=0 設定", kind];
            continue;
        }

        MIColumnInfo *relPK = [relTable primaryKeyColumn]
            ?: [relTable firstColumnMatchingAny:[spec objectForKey:@"fks"]]
            ?: [relTable firstColumnMatchingAny:@[ @"pid", @"id" ]];
        MIColumnInfo *relNameCol = [relTable firstColumnMatchingAny:[spec objectForKey:@"nameCols"]];
        if (!relPK || !relNameCol) {
            [logger log:@"[DB] %@ スキップ (PKまたは名称カラム不明)", kind];
            continue;
        }

        // Exact-name search first, then case-insensitive match
        NSString *searchSQL = [NSString stringWithFormat:@"SELECT %@, %@ FROM %@;",
                               MIQuoteIdent(relPK.name), MIQuoteIdent(relNameCol.name), MIQuoteIdent(relTable.name)];
        sqlite3_stmt *sStmt = NULL;
        int64_t exactPID = 0, ciPID = 0;
        BOOL hasExact = NO, hasCI = NO;
        if (sqlite3_prepare_v2(db, searchSQL.UTF8String, -1, &sStmt, NULL) == SQLITE_OK) {
            while (sqlite3_step(sStmt) == SQLITE_ROW) {
                int64_t candPid = sqlite3_column_int64(sStmt, 0);
                const unsigned char *cTxt = sqlite3_column_text(sStmt, 1);
                NSString *candName = cTxt ? [NSString stringWithUTF8String:(const char *)cTxt] : @"";
                if ([candName isEqualToString:targetVal]) {
                    hasExact = YES;
                    exactPID = candPid;
                    break;
                }
                if (!hasCI && [candName compare:targetVal options:NSCaseInsensitiveSearch] == NSOrderedSame) {
                    hasCI = YES;
                    ciPID = candPid;
                }
            }
            sqlite3_finalize(sStmt);
        }

        int64_t resolvedPID = 0;
        if (hasExact || hasCI) {
            resolvedPID = hasExact ? exactPID : ciPID;
            [logger log:@"[DB] %@ 既存再利用: \"%@\" (pid=%lld)", kind, targetVal, resolvedPID];
            if ([kind isEqualToString:@"album"]) res.albumReused = YES;
            if ([kind isEqualToString:@"item_artist"]) {
                res.artistReused = YES;
                reusedArtistTable = relTable;
                reusedArtistPKCol = relPK.name;
                reusedArtistPID = resolvedPID;
            }
            // Legacy fixture compatibility if track_count exists
            NSMutableArray<NSString *> *incClauses = [NSMutableArray array];
            for (MIColumnInfo *ci in relTable.columns) {
                if (MIColumnIsTrackCount(ci.lowerName)) {
                    [incClauses addObject:[NSString stringWithFormat:@"%@ = COALESCE(%@, 0) + 1",
                                           MIQuoteIdent(ci.name), MIQuoteIdent(ci.name)]];
                }
            }
            if (incClauses.count > 0) {
                NSString *updSQL = [NSString stringWithFormat:@"UPDATE %@ SET %@ WHERE %@ = ?;",
                                    MIQuoteIdent(relTable.name),
                                    [incClauses componentsJoinedByString:@", "],
                                    MIQuoteIdent(relPK.name)];
                sqlite3_stmt *uStmt = NULL;
                if (sqlite3_prepare_v2(db, updSQL.UTF8String, -1, &uStmt, NULL) == SQLITE_OK) {
                    sqlite3_bind_int64(uStmt, 1, resolvedPID);
                    sqlite3_step(uStmt);
                    sqlite3_finalize(uStmt);
                }
            }
        } else {
            MIDBValue *oldFKVal = [bestItemRow objectForKey:fkCol.lowerName];
            int64_t oldRelPID = (oldFKVal && oldFKVal.storageType == SQLITE_INTEGER) ? oldFKVal.intVal : 0;
            NSMutableDictionary<NSString *, MIDBValue *> *templateRelRow = nil;
            if (oldRelPID != 0) {
                templateRelRow = MIFetchRowForPID(db, relTable, relPK.name, oldRelPID, YES);
            } else {
                templateRelRow = MIFetchRowForPID(db, relTable, relPK.name, 0, YES);
            }
            int64_t tmplRelPIDForRev = 0;
            if (templateRelRow) {
                MIDBValue *tv = [templateRelRow objectForKey:relPK.lowerName];
                tmplRelPIDForRev = tv ? tv.intVal : 0;
                MIDBValue *tname = [templateRelRow objectForKey:relNameCol.lowerName];
                if (tname.textVal.length) [templateEntityNames setObject:tname.textVal forKey:kind];
            } else {
                templateRelRow = [NSMutableDictionary dictionary];
            }

            resolvedPID = MIGenerateMimickedPIDForTable(db, relTable.name, relPK.name, revTablePre, nil);
            NSMutableDictionary<NSString *, MIDBValue *> *newRelRow = [templateRelRow mutableCopy];
            for (MIColumnInfo *ci in relTable.columns) {
                NSString *ln = ci.lowerName;
                if ([ln isEqualToString:relPK.lowerName]) {
                    [newRelRow setObject:[MIDBValue intValue:resolvedPID] forKey:ln];
                } else if ([[spec objectForKey:@"nameCols"] containsObject:ln]) {
                    [newRelRow setObject:[MIDBValue textValue:targetVal] forKey:ln];
                } else if ([[spec objectForKey:@"sortCols"] containsObject:ln]) {
                    [newRelRow setObject:[MIDBValue textValue:MISortString(targetVal)] forKey:ln];
                } else if ([ln isEqualToString:@"representative_item_pid"] || [ln isEqualToString:@"item_pid"]) {
                    [newRelRow setObject:[MIDBValue intValue:newItemPID] forKey:ln];
                } else if ([colPidMap objectForKey:ln]) {
                    [newRelRow setObject:[MIDBValue intValue:[[colPidMap objectForKey:ln] longLongValue]] forKey:ln];
                } else if ([ln isEqualToString:@"grouping_key"] || [ln isEqualToString:@"artist_grouping_key"] || [ln isEqualToString:@"app_data"]) {
                    [newRelRow setObject:(ci.notNull ? [MIDBValue blobValue:[NSData data]] : [MIDBValue nullValue]) forKey:ln];
                } else if ([ln isEqualToString:@"cloud_library_id"]) {
                    [newRelRow setObject:[MIDBValue textValue:@""] forKey:ln];
                } else if ([ln isEqualToString:@"cloud_status"] || [ln isEqualToString:@"sync_id"] ||
                           [ln isEqualToString:@"store_id"] || [ln hasPrefix:@"store_"] ||
                           [ln rangeOfString:@"keep_local"].location != NSNotFound ||
                           [ln isEqualToString:@"liked_state"] || [ln isEqualToString:@"liked_state_changed_date"] ||
                           [ln isEqualToString:@"user_rating"] || [ln isEqualToString:@"user_rating_is_derived"] ||
                           [ln isEqualToString:@"date_played_local"] ||
                           [ln isEqualToString:@"all_compilations"] || [ln isEqualToString:@"is_unknown"] ||
                           [ln isEqualToString:@"editorial_notes"] || [ln isEqualToString:@"cloud_channel_name"] ||
                           [ln isEqualToString:@"is_followed"] || [ln isEqualToString:@"is_prerelease"] ||
                           [ln isEqualToString:@"release_event_aux_info"] || [ln isEqualToString:@"expected_release_date"] ||
                           [ln isEqualToString:@"content_timestamp"] ||
                           [ln isEqualToString:@"cloud_universal_library_id"] || [ln isEqualToString:@"feed_url"]) {
                    [newRelRow setObject:MINullOrEmptyTextForColumn(ci) forKey:ln];
                } else if ([ln isEqualToString:@"album_year"]) {
                    int64_t yr = (metadata.year > 0) ? (int64_t)metadata.year : 0;
                    [newRelRow setObject:[MIDBValue intValue:yr] forKey:ln];
                } else if ([ln isEqualToString:@"date_released"]) {
                    [newRelRow setObject:MIZeroValueForColumn(ci) forKey:ln];
                } else if ([ln isEqualToString:@"album_type"]) {
                    [newRelRow setObject:[MIDBValue intValue:1] forKey:ln];
                } else if (MIColumnIsTrackCount(ln) || [ln isEqualToString:@"album_count"]) {
                    [newRelRow setObject:[MIDBValue intValue:1] forKey:ln];
                } else if ([relTable.singleUniqueColumnsLower containsObject:ln] && [ci isNumericLike]) {
                    [newRelRow setObject:[MIDBValue intValue:MIGenerateMimickedPIDForTable(db, relTable.name, ci.name, nil, nil)] forKey:ln];
                }
            }

            NSString *insErr = nil;
            if (!MIUpsertRowForPID(db, relTable, relPK.name, resolvedPID, newRelRow, logger, &insErr)) {
                return failAndRollback(insErr);
            }
            [logger log:@"[DB] %@ 新規作成: \"%@\" (pid=%lld)", kind, targetVal, resolvedPID];
            if ([kind isEqualToString:@"album"]) createdNewAlbum = YES;
            if (tmplRelPIDForRev != 0) {
                [createdEntitiesForRevision addObject:@{
                    @"label": kind,
                    @"oldPID": @(tmplRelPIDForRev),
                    @"newPID": @(resolvedPID)
                }];
            }
        }

        for (NSString *alias in [spec objectForKey:@"fks"]) {
            [colPidMap setObject:@(resolvedPID) forKey:alias.lowercaseString];
        }
    }

    if (createdNewAlbum && reusedArtistTable && reusedArtistPID != 0) {
        MIColumnInfo *albCntCol = [reusedArtistTable columnNamedInsensitive:@"album_count"];
        if (albCntCol) {
            NSString *updAlbCnt = [NSString stringWithFormat:@"UPDATE %@ SET %@ = COALESCE(%@, 0) + 1 WHERE %@ = ?;",
                                   MIQuoteIdent(reusedArtistTable.name),
                                   MIQuoteIdent(albCntCol.name),
                                   MIQuoteIdent(albCntCol.name),
                                   MIQuoteIdent(reusedArtistPKCol)];
            sqlite3_stmt *acStmt = NULL;
            if (sqlite3_prepare_v2(db, updAlbCnt.UTF8String, -1, &acStmt, NULL) == SQLITE_OK) {
                sqlite3_bind_int64(acStmt, 1, reusedArtistPID);
                sqlite3_step(acStmt);
                sqlite3_finalize(acStmt);
            }
        }
    }

    // 1. Insert item row
    NSMutableDictionary<NSString *, MIDBValue *> *newItemRow = [bestItemRow mutableCopy];
    for (MIColumnInfo *ci in itemTable.columns) {
        NSString *ln = ci.lowerName;
        if ([ln isEqualToString:itemPK.lowerName]) {
            [newItemRow setObject:[MIDBValue intValue:newItemPID] forKey:ln];
        } else if ([colPidMap objectForKey:ln]) {
            [newItemRow setObject:[MIDBValue intValue:[[colPidMap objectForKey:ln] longLongValue]] forKey:ln];
        } else if ([ln isEqualToString:@"composer_order"] && !newComposer.length) {
            [newItemRow setObject:[MIDBValue intValue:0] forKey:ln];
        } else if ([ln isEqualToString:@"composer_order_section"] && !newComposer.length) {
            [newItemRow setObject:[MIDBValue intValue:37] forKey:ln];
        } else if ([ln isEqualToString:@"genre_order"] && !newGenre.length) {
            [newItemRow setObject:[MIDBValue intValue:0] forKey:ln];
        } else if ([ln isEqualToString:@"genre_order_section"] && !newGenre.length) {
            [newItemRow setObject:[MIDBValue intValue:37] forKey:ln];
        } else if ([ln isEqualToString:@"track_number"] || [ln isEqualToString:@"track_num"]) {
            [newItemRow setObject:[MIDBValue intValue:(metadata.trackNumber > 0 ? metadata.trackNumber : 1)] forKey:ln];
        } else if ([ln isEqualToString:@"disc_number"] || [ln isEqualToString:@"disc_num"]) {
            [newItemRow setObject:[MIDBValue intValue:(metadata.discNumber > 0 ? metadata.discNumber : 1)] forKey:ln];
        } else if ([ln isEqualToString:@"in_my_library"]) {
            [newItemRow setObject:[MIDBValue intValue:1] forKey:ln];
        } else if ([ln isEqualToString:@"keep_local"] || [ln hasPrefix:@"keep_local_"]) {
            [newItemRow setObject:[MIDBValue intValue:0] forKey:ln];
        } else if ([ln isEqualToString:@"date_added"] || [ln isEqualToString:@"date_downloaded"]) {
            [newItemRow setObject:MICurrentDateValueForColumn(ci, dateUnit, [bestItemRow objectForKey:ln]) forKey:ln];
        } else if ([ln isEqualToString:@"base_location_id"] && usedFallbackLocation) {
            [newItemRow setObject:[MIDBValue intValue:0] forKey:ln];
        } else if ([ln isEqualToString:@"album_year"]) {
            [newItemRow setObject:[MIDBValue intValue:(metadata.year > 0 ? metadata.year : 0)] forKey:ln];
        } else if ([ln isEqualToString:@"title"]) {
            [newItemRow setObject:[MIDBValue textValue:newTitle] forKey:ln];
        } else if ([ln isEqualToString:@"sort_title"]) {
            [newItemRow setObject:[MIDBValue textValue:MISortString(newTitle)] forKey:ln];
        } else if ([itemTable.singleUniqueColumnsLower containsObject:ln] && [ci isNumericLike]) {
            [newItemRow setObject:[MIDBValue intValue:MIGenerateMimickedPIDForTable(db, itemTable.name, ci.name, nil, nil)] forKey:ln];
        }
    }
    if (usedFallbackLocation && [itemTable columnNamedInsensitive:@"base_location_id"]) {
        [logger log:@"[DB][FALLBACK] item.base_location_id=0 (iTunes_Control/Music/F00フォールバック用)"];
    }
    [logger log:@"[DB] sorting approximation: item *_order/*_order_section columns cloned from template (sort_map untouched%@)",
     !newComposer.length ? @", composer=0/37" : @""];

    NSString *itemInsErr = nil;
    if (!MIInsertRowIntoTable(db, itemTable, newItemRow, NO, &itemInsErr)) {
        return failAndRollback(itemInsErr);
    }
    [logger log:@"[DB] item挿入完了: item_pid=%lld title=\"%@\"", newItemPID, newTitle];

    // 2. Insert (upsert) item_extra row
    NSMutableDictionary<NSString *, MIDBValue *> *newExtraRow = [bestExtraRow mutableCopy];
    NSSet<NSString *> *extraClearTextCols = [NSSet setWithObjects:
        @"comment", @"comments", @"grouping", @"description", @"description_long",
        @"long_description", @"collection_description", @"copyright", @"version",
        @"display_version", nil];
    for (MIColumnInfo *ci in extraTable.columns) {
        NSString *ln = ci.lowerName;
        if ([ln isEqualToString:extraPK.lowerName]) {
            [newExtraRow setObject:[MIDBValue intValue:newItemPID] forKey:ln];
        } else if ([ln isEqualToString:extraTitleCol.lowerName]) {
            [newExtraRow setObject:[MIDBValue textValue:newTitle] forKey:ln];
        } else if ([ln isEqualToString:@"sort_title"]) {
            [newExtraRow setObject:[MIDBValue textValue:MISortString(newTitle)] forKey:ln];
        } else if ([ln isEqualToString:extraLocCol.lowerName]) {
            [newExtraRow setObject:[MIDBValue textValue:targetLocation] forKey:ln];
        } else if ([ln isEqualToString:@"disc_count"]) {
            NSInteger dc = (metadata.discCount > 0) ? metadata.discCount : ((metadata.discNumber > 0) ? metadata.discNumber : 1);
            [newExtraRow setObject:[MIDBValue intValue:dc] forKey:ln];
        } else if ([ln isEqualToString:@"track_count"]) {
            NSInteger tc = (metadata.trackCount > 0) ? metadata.trackCount : ((metadata.trackNumber > 0) ? metadata.trackNumber : 1);
            [newExtraRow setObject:[MIDBValue intValue:tc] forKey:ln];
        } else if ([ln isEqualToString:@"total_time_ms"]) {
            double ms = round(metadata.durationSeconds * 1000.0);
            if ([ci isFloatLike] || [[bestExtraRow objectForKey:ln] storageType] == SQLITE_FLOAT) {
                [newExtraRow setObject:[MIDBValue doubleValue:ms] forKey:ln];
            } else {
                [newExtraRow setObject:[MIDBValue intValue:(int64_t)llround(ms)] forKey:ln];
            }
        } else if ([ln isEqualToString:@"year"]) {
            [newExtraRow setObject:[MIDBValue intValue:(metadata.year > 0 ? metadata.year : 0)] forKey:ln];
        } else if ([ln isEqualToString:@"file_size"] || [ln isEqualToString:@"size"]) {
            [newExtraRow setObject:[MIDBValue intValue:(int64_t)metadata.fileSize] forKey:ln];
        } else if ([ln isEqualToString:@"date_modified"]) {
            [newExtraRow setObject:MICurrentDateValueForColumn(ci, dateUnit, [bestExtraRow objectForKey:ln]) forKey:ln];
        } else if ([ln isEqualToString:@"integrity"]) {
            [newExtraRow setObject:(ci.notNull ? [MIDBValue blobValue:[NSData data]] : [MIDBValue nullValue]) forKey:ln];
        } else if ([ln isEqualToString:@"genius_id"] || [ln isEqualToString:@"pending_genius_checksum"]) {
            [newExtraRow setObject:[MIDBValue intValue:0] forKey:ln];
        } else if ([extraClearTextCols containsObject:ln] || [ln hasPrefix:@"classical_"]) {
            [newExtraRow setObject:MIClearedValueForColumn(ci) forKey:ln];
        } else if (MIColumnIsPlayedOrSkippedOrRating(ln)) {
            [newExtraRow setObject:MIZeroValueForColumn(ci) forKey:ln];
        } else if ([extraTable.singleUniqueColumnsLower containsObject:ln] && [ci isNumericLike]) {
            [newExtraRow setObject:[MIDBValue intValue:MIGenerateMimickedPIDForTable(db, extraTable.name, ci.name, nil, nil)] forKey:ln];
        }
    }

    NSString *extraInsErr = nil;
    if (!MIUpsertRowForPID(db, extraTable, extraPK.name, newItemPID, newExtraRow, logger, &extraInsErr)) {
        return failAndRollback(extraInsErr);
    }
    [logger log:@"[DB] item_extra挿入完了: location=\"%@\" media_kind=%@ location_kind_id=%@",
     targetLocation,
     MIFormatDBValue(newExtraRow, @"media_kind"),
     MIFormatDBValue(newExtraRow, @"location_kind_id")];

    // 3. Dedicated real ML3 satellite upserts
    MITableSchema *pbTable = MIFindTableIn(tables, @[ @"item_playback" ]);
    if (pbTable) {
        [handledTablesLower addObject:pbTable.lowerName];
        NSMutableDictionary<NSString *, MIDBValue *> *pbTmpl = tmpl.playbackRow
            ?: MIFetchRowForPID(db, pbTable, @"item_pid", templateItemPID, YES)
            ?: [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, MIDBValue *> *newPB = [pbTmpl mutableCopy];

        double tmplTotalMs = [[bestExtraRow objectForKey:@"total_time_ms"] numericAsDouble];
        double tmplPlayDur = [[pbTmpl objectForKey:@"duration"] numericAsDouble];
        BOOL pbDurInSeconds = YES;
        if (tmplTotalMs > 0.0 && tmplPlayDur > 0.0) {
            pbDurInSeconds = ((tmplTotalMs / tmplPlayDur) > 500.0);
        } else if (tmplPlayDur > 10000.0) {
            pbDurInSeconds = NO;
        }
        double tmplBR = [[pbTmpl objectForKey:@"bit_rate"] numericAsDouble];
        BOOL brIsBps = (tmplBR > 10000.0);

        NSString *audioExt = targetLocation.pathExtension.lowercaseString;
        if (!audioExt.length && metadata.sourcePath.length) {
            audioExt = metadata.sourcePath.pathExtension.lowercaseString;
        }
        if (!audioExt.length) {
            audioExt = @"mp3";
        }
        const int64_t kMP3CodecType = 778924083LL;  // '.mp3' (0x2e6d7033)
        const int64_t kMP4ACodecType = 1836069985LL; // 'mp4a' (0x6d703461)
        BOOL isM4AOrAAC = ([audioExt isEqualToString:@"m4a"] || [audioExt isEqualToString:@"aac"]);
        NSString *playbackFormat = isM4AOrAAC ? @"m4a" : @"MP3";
        int64_t playbackCodecType = isM4AOrAAC ? kMP4ACodecType : kMP3CodecType;

        for (MIColumnInfo *ci in pbTable.columns) {
            NSString *ln = ci.lowerName;
            if ([ln isEqualToString:@"item_pid"]) {
                [newPB setObject:[MIDBValue intValue:newItemPID] forKey:ln];
            } else if ([ln isEqualToString:@"bit_rate"]) {
                if (metadata.bitRateBps > 0.0) {
                    double val = brIsBps ? metadata.bitRateBps : (metadata.bitRateBps / 1000.0);
                    [newPB setObject:[ci isFloatLike] ? [MIDBValue doubleValue:val] : [MIDBValue intValue:(int64_t)llround(val)] forKey:ln];
                }
            } else if ([ln isEqualToString:@"sample_rate"]) {
                if (metadata.sampleRateHz > 0.0) {
                    [newPB setObject:[ci isFloatLike] ? [MIDBValue doubleValue:metadata.sampleRateHz] : [MIDBValue intValue:(int64_t)llround(metadata.sampleRateHz)] forKey:ln];
                }
            } else if ([ln isEqualToString:@"duration"]) {
                double val = pbDurInSeconds ? metadata.durationSeconds : round(metadata.durationSeconds * 1000.0);
                MIDBValue *tv = [pbTmpl objectForKey:ln];
                if ([ci isFloatLike] || (tv && tv.storageType == SQLITE_FLOAT)) {
                    [newPB setObject:[MIDBValue doubleValue:val] forKey:ln];
                } else {
                    [newPB setObject:[MIDBValue intValue:(int64_t)llround(val)] forKey:ln];
                }
            } else if ([ln isEqualToString:@"format"]) {
                [newPB setObject:[MIDBValue textValue:playbackFormat] forKey:ln];
            } else if ([ln isEqualToString:@"codec_type"]) {
                [newPB setObject:[MIDBValue intValue:playbackCodecType] forKey:ln];
            } else if ([ln isEqualToString:@"codec_subtype"] || [ln isEqualToString:@"has_video"]) {
                [newPB setObject:[MIDBValue intValue:0] forKey:ln];
            } else if ([ln isEqualToString:@"data_url"] || [ln isEqualToString:@"eq_preset"]) {
                [newPB setObject:(ci.notNull ? [MIDBValue textValue:@""] : [MIDBValue nullValue]) forKey:ln];
            } else if ([ln isEqualToString:@"start_time_ms"] || [ln isEqualToString:@"stop_time_ms"] ||
                       [ln hasPrefix:@"gapless_"] || [ln rangeOfString:@"volume"].location != NSNotFound) {
                [newPB setObject:MIZeroValueForColumn(ci) forKey:ln];
            }
        }
        NSString *pbErr = nil;
        if (!MIUpsertRowForPID(db, pbTable, @"item_pid", newItemPID, newPB, logger, &pbErr)) {
            return failAndRollback(pbErr);
        }
        [logger log:@"[DB] item_playback挿入完了 (ext=.%@ format=\"%@\" codec_type=%lld codec_subtype=0 audio_format=%@ bit_rate=%@ sample_rate=%@ duration=%@ durationUnit=%s)",
         audioExt,
         playbackFormat,
         playbackCodecType,
         MIFormatDBValue(newPB, @"audio_format"),
         MIFormatDBValue(newPB, @"bit_rate"),
         MIFormatDBValue(newPB, @"sample_rate"),
         MIFormatDBValue(newPB, @"duration"),
         pbDurInSeconds ? "sec" : "ms"];
    }

    MITableSchema *stateTable = MIFindTableIn(tables, @[ @"item_state" ]);
    if (stateTable) {
        [handledTablesLower addObject:stateTable.lowerName];
        NSMutableDictionary<NSString *, MIDBValue *> *stTmpl = tmpl.stateRow
            ?: MIFetchRowForPID(db, stateTable, @"item_pid", templateItemPID, YES)
            ?: [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, MIDBValue *> *newState = [stTmpl mutableCopy];

        int64_t statePersistentID = newItemPID;
        if ([stateTable columnNamedInsensitive:@"persistent_id"] &&
            MIPersistentIDExistsForOtherItem(db, stateTable, statePersistentID, newItemPID)) {
            statePersistentID = MIGenerateMimickedPIDForTable(db, stateTable.name, @"persistent_id", nil, nil);
        }

        for (MIColumnInfo *ci in stateTable.columns) {
            NSString *ln = ci.lowerName;
            if ([ln isEqualToString:@"item_pid"]) {
                [newState setObject:[MIDBValue intValue:newItemPID] forKey:ln];
            } else if ([ln isEqualToString:@"persistent_id"]) {
                [newState setObject:[MIDBValue intValue:statePersistentID] forKey:ln];
            } else if ([ln isEqualToString:@"contained_persistent_id"]) {
                [newState setObject:[MIDBValue intValue:0] forKey:ln];
            } else if ([ln isEqualToString:@"title"]) {
                [newState setObject:[MIDBValue textValue:newTitle] forKey:ln];
            } else if ([ln isEqualToString:@"location"]) {
                [newState setObject:[MIDBValue textValue:targetLocation] forKey:ln];
            } else if ([ln isEqualToString:@"is_library_added"] ||
                       [ln isEqualToString:@"contains_downloaded_or_purchased_content"] ||
                       [ln isEqualToString:@"has_non_purgeable_asset"] ||
                       [ln isEqualToString:@"is_supported_type"]) {
                [newState setObject:[MIDBValue intValue:1] forKey:ln];
            } else if ([ln isEqualToString:@"is_protected"] ||
                       [ln isEqualToString:@"is_placeholder"] ||
                       [ln isEqualToString:@"catalog_asset_requires_subscription"] ||
                       [ln isEqualToString:@"catalog_asset_requires_user_upload"] ||
                       [ln isEqualToString:@"has_redownloadable_catalog_asset"] ||
                       [ln isEqualToString:@"has_non_purgeable_subscription_protected_local_asset"] ||
                       [ln isEqualToString:@"liked_state"] ||
                       [ln isEqualToString:@"liked_state_changed_date"] ||
                       [ln isEqualToString:@"has_apple_music_drm"] ||
                       [ln isEqualToString:@"is_temporary_cloud_download"] ||
                       [ln isEqualToString:@"is_non_library_owned_subscription_content"] ||
                       [ln isEqualToString:@"needs_reporting"] ||
                       [ln isEqualToString:@"is_library_added_container"] ||
                       [ln isEqualToString:@"is_library_add_eligible"] ||
                       [ln isEqualToString:@"is_home_sharing_asset_available"] ||
                       [ln hasPrefix:@"keep_local_"]) {
                [newState setObject:[MIDBValue intValue:0] forKey:ln];
            } else if ([ln rangeOfString:@"adam_id"].location != NSNotFound ||
                       [ln rangeOfString:@"cloud"].location != NSNotFound ||
                       [ln rangeOfString:@"redownload"].location != NSNotFound ||
                       [ln rangeOfString:@"store"].location != NSNotFound ||
                       [ln rangeOfString:@"account_id"].location != NSNotFound ||
                       [ln rangeOfString:@"purchase"].location != NSNotFound ||
                       [ln rangeOfString:@"radio_station"].location != NSNotFound ||
                       [ln hasPrefix:@"hls_"] ||
                       [ln isEqualToString:@"sync_id"] ||
                       [ln isEqualToString:@"matched_status"] ||
                       [ln isEqualToString:@"playback_endpoint_type"] ||
                       [ln isEqualToString:@"database_id"] ||
                       [ln isEqualToString:@"person_id"] ||
                       [ln isEqualToString:@"recommendation_id"] ||
                       [ln isEqualToString:@"container_unique_id"] ||
                       [ln isEqualToString:@"handoff_correlation_id"] ||
                       [ln isEqualToString:@"content_item_id"] ||
                       [ln isEqualToString:@"lyrics_id"] ||
                       [ln isEqualToString:@"vendor_id"] ||
                       [ln isEqualToString:@"opaque_id"] ||
                       [ln isEqualToString:@"version_hash"] ||
                       [ln isEqualToString:@"social_profile_id"]) {
                [newState setObject:MIClearedValueForColumn(ci) forKey:ln];
            }
        }
        NSString *stErr = nil;
        if (!MIUpsertRowForPID(db, stateTable, @"item_pid", newItemPID, newState, logger, &stErr)) {
            return failAndRollback(stErr);
        }
        [logger log:@"[DB] item_state挿入完了 (persistent_id=%lld is_protected=0 is_library_added=1)", statePersistentID];
    }

    MITableSchema *storeTable = MIFindTableIn(tables, @[ @"item_store" ]);
    if (storeTable) {
        [handledTablesLower addObject:storeTable.lowerName];
        NSMutableDictionary<NSString *, MIDBValue *> *storeTmpl = tmpl.storeRow
            ?: MIFetchRowForPID(db, storeTable, @"item_pid", templateItemPID, YES)
            ?: [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, MIDBValue *> *newStore = [storeTmpl mutableCopy];
        for (MIColumnInfo *ci in storeTable.columns) {
            NSString *ln = ci.lowerName;
            if ([ln isEqualToString:@"item_pid"]) {
                [newStore setObject:[MIDBValue intValue:newItemPID] forKey:ln];
            } else {
                [newStore setObject:MIClearedValueForColumn(ci) forKey:ln];
            }
        }
        NSString *storeErr = nil;
        if (!MIUpsertRowForPID(db, storeTable, @"item_pid", newItemPID, newStore, logger, &storeErr)) {
            return failAndRollback(storeErr);
        }
        [logger log:@"[DB] item_store挿入完了 (store/cloud/sub/dates cleared)"];
    }

    MITableSchema *statsTable = MIFindTableIn(tables, @[ @"item_stats" ]);
    if (statsTable) {
        [handledTablesLower addObject:statsTable.lowerName];
        NSMutableDictionary<NSString *, MIDBValue *> *statsTmpl =
            MIFetchRowForPID(db, statsTable, @"item_pid", templateItemPID, YES)
            ?: [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, MIDBValue *> *newStats = [statsTmpl mutableCopy];
        for (MIColumnInfo *ci in statsTable.columns) {
            NSString *ln = ci.lowerName;
            if ([ln isEqualToString:@"item_pid"]) {
                [newStats setObject:[MIDBValue intValue:newItemPID] forKey:ln];
            } else if ([ln isEqualToString:@"download_identifier"]) {
                [newStats setObject:MINullOrEmptyTextForColumn(ci) forKey:ln];
            } else {
                [newStats setObject:MIClearedValueForColumn(ci) forKey:ln];
            }
        }
        NSString *statsErr = nil;
        if (!MIUpsertRowForPID(db, statsTable, @"item_pid", newItemPID, newStats, logger, &statsErr)) {
            return failAndRollback(statsErr);
        }
        [logger log:@"[DB] item_stats挿入完了"];
    }

    MITableSchema *videoTable = MIFindTableIn(tables, @[ @"item_video" ]);
    if (videoTable) {
        [handledTablesLower addObject:videoTable.lowerName];
        NSMutableDictionary<NSString *, MIDBValue *> *vTmpl =
            MIFetchRowForPID(db, videoTable, @"item_pid", templateItemPID, YES)
            ?: [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, MIDBValue *> *newVideo = [vTmpl mutableCopy];
        [newVideo setObject:[MIDBValue intValue:newItemPID] forKey:@"item_pid"];
        for (MIColumnInfo *ci in videoTable.columns) {
            if ([ci.lowerName rangeOfString:@"screenshot"].location != NSNotFound) {
                [newVideo setObject:MINullOrEmptyTextForColumn(ci) forKey:ci.lowerName];
            }
        }
        NSString *vErr = nil;
        if (!MIUpsertRowForPID(db, videoTable, @"item_pid", newItemPID, newVideo, logger, &vErr)) {
            return failAndRollback(vErr);
        }
        [logger log:@"[DB] item_video挿入完了"];
    }

    MITableSchema *chapterTable = MIFindTableIn(tables, @[ @"chapter" ]);
    if (chapterTable) {
        [handledTablesLower addObject:chapterTable.lowerName];
        NSMutableDictionary<NSString *, MIDBValue *> *newChapter = [NSMutableDictionary dictionary];
        for (MIColumnInfo *ci in chapterTable.columns) {
            if ([ci.lowerName isEqualToString:@"item_pid"]) {
                [newChapter setObject:[MIDBValue intValue:newItemPID] forKey:ci.lowerName];
            } else {
                [newChapter setObject:(ci.notNull ? MIClearedValueForColumn(ci) : [MIDBValue nullValue]) forKey:ci.lowerName];
            }
        }
        NSString *cErr = nil;
        if (!MIUpsertRowForPID(db, chapterTable, @"item_pid", newItemPID, newChapter, logger, &cErr)) {
            return failAndRollback(cErr);
        }
        [logger log:@"[DB] chapter挿入完了"];
    }

    MITableSchema *lyricsTable = MIFindTableIn(tables, @[ @"lyrics" ]);
    if (lyricsTable) {
        [handledTablesLower addObject:lyricsTable.lowerName];
        NSMutableDictionary<NSString *, MIDBValue *> *lTmpl =
            MIFetchRowForPID(db, lyricsTable, @"item_pid", templateItemPID, YES)
            ?: [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, MIDBValue *> *newLyrics = [lTmpl mutableCopy];
        for (MIColumnInfo *ci in lyricsTable.columns) {
            NSString *ln = ci.lowerName;
            if ([ln isEqualToString:@"item_pid"]) {
                [newLyrics setObject:[MIDBValue intValue:newItemPID] forKey:ln];
            } else if ([ln isEqualToString:@"lyrics"]) {
                [newLyrics setObject:[MIDBValue textValue:@""] forKey:ln];
            } else {
                [newLyrics setObject:MIClearedValueForColumn(ci) forKey:ln];
            }
        }
        NSString *lErr = nil;
        if (!MIUpsertRowForPID(db, lyricsTable, @"item_pid", newItemPID, newLyrics, logger, &lErr)) {
            return failAndRollback(lErr);
        }
        [logger log:@"[DB] lyrics挿入完了"];
    }

    // Handle item_search (real 6-col integer table inside txn; or virtual FTS5 via SAVEPOINT)
    MITableSchema *itemSearchTable = MIFindTableIn(tables, @[ @"item_search" ]);
    if (itemSearchTable && !itemSearchTable.isVirtual) {
        [handledTablesLower addObject:itemSearchTable.lowerName];
        NSMutableDictionary<NSString *, MIDBValue *> *sTmpl =
            MIFetchRowForPID(db, itemSearchTable, @"item_pid", templateItemPID, YES)
            ?: [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, MIDBValue *> *newSearch = [sTmpl mutableCopy];
        for (MIColumnInfo *ci in itemSearchTable.columns) {
            NSString *ln = ci.lowerName;
            if ([ln isEqualToString:@"item_pid"]) {
                [newSearch setObject:[MIDBValue intValue:newItemPID] forKey:ln];
            } else {
                MIDBValue *orig = [sTmpl objectForKey:ln];
                if (orig && orig.storageType == SQLITE_TEXT) {
                    if ([ln rangeOfString:@"title"].location != NSNotFound) [newSearch setObject:[MIDBValue textValue:newTitle] forKey:ln];
                    else if ([ln rangeOfString:@"album_artist"].location != NSNotFound) [newSearch setObject:[MIDBValue textValue:newAlbumArtist] forKey:ln];
                    else if ([ln rangeOfString:@"artist"].location != NSNotFound) [newSearch setObject:[MIDBValue textValue:newArtist] forKey:ln];
                    else if ([ln rangeOfString:@"album"].location != NSNotFound) [newSearch setObject:[MIDBValue textValue:newAlbum] forKey:ln];
                    else if ([ln rangeOfString:@"composer"].location != NSNotFound) [newSearch setObject:[MIDBValue textValue:newComposer] forKey:ln];
                }
                // Integer search columns keep template integers verbatim
            }
        }
        NSString *isErr = nil;
        if (!MIUpsertRowForPID(db, itemSearchTable, @"item_pid", newItemPID, newSearch, logger, &isErr)) {
            return failAndRollback(isErr);
        }
        res.ftsUpdated = YES;
        [logger log:@"[DB] item_search挿入完了 (integers cloned from template)"];
    }

    // Clone entity_revision rows inside transaction
    MITableSchema *revTable = MIFindTableIn(tables, @[ @"entity_revision" ]);
    if (revTable) {
        [handledTablesLower addObject:revTable.lowerName];
        NSMutableArray<NSDictionary *> *revPairs = [NSMutableArray array];
        [revPairs addObject:@{ @"label": @"item", @"oldPID": @(templateItemPID), @"newPID": @(newItemPID) }];
        for (NSDictionary *created in createdEntitiesForRevision) {
            [revPairs addObject:created];
        }
        NSString *revErr = nil;
        if (![self cloneEntityRevisionRowsInDB:db revisionTable:revTable pairs:revPairs logger:logger error:&revErr]) {
            return failAndRollback(revErr ?: @"entity_revision複製失敗");
        }
    }

    // Best-effort artwork registration inside SAVEPOINT (never fails track import)
    if (metadata.artworkJPEGData.length > 0) {
        NSString *resolvedMediaRoot = mediaRoot.length ? mediaRoot : MIMediaRootFromDBPath(dbPath);
        int64_t tmplAlbumPID = [[bestItemRow objectForKey:@"album_pid"] intVal];
        int64_t finalAlbumPID = [[colPidMap objectForKey:@"album_pid"] longLongValue];
        BOOL artRegistered = NO;
        NSString *artPath = nil;
        MIRegisterArtworkBestEffort(db, tables, resolvedMediaRoot, grantBlock,
                                    metadata.artworkJPEGData, templateItemPID, tmplAlbumPID,
                                    newItemPID, finalAlbumPID, res.albumReused, logger, warnings,
                                    &artPath, &artRegistered);
        writtenArtworkPath = artPath;
        res.artworkRegistered = artRegistered;
        res.artworkFilePath = artPath;
        if (artRegistered) {
            [handledTablesLower addObject:@"artwork"];
            [handledTablesLower addObject:@"artwork_token"];
            [handledTablesLower addObject:@"best_artwork_token"];
        }
    }

    // Handle remaining tables: skips (sort_map, container*, playlist_*, artwork*), virtual FTS, global untouched
    for (MITableSchema *t in tables) {
        if ([handledTablesLower containsObject:t.lowerName]) continue;

        if ([t.lowerName isEqualToString:@"sort_map"] ||
            [t.lowerName isEqualToString:@"container"] ||
            [t.lowerName isEqualToString:@"container_item"] ||
            [t.lowerName hasPrefix:@"container_"] ||
            [t.lowerName hasPrefix:@"playlist_"] ||
            [t.lowerName hasPrefix:@"artwork"] ||
            [t.lowerName isEqualToString:@"best_artwork_token"] ||
            [t.lowerName hasPrefix:@"best_artwork"]) {
            [skippedTables addObject:t.name];
            [logger log:@"[DB] SKIP %@ (%@)", t.name,
             [t.lowerName isEqualToString:@"sort_map"] ? @"name_order UNIQUE" : @"container/artwork"];
            continue;
        }

        BOOL isSearchOrFTS = t.isVirtual ||
            ([t.lowerName rangeOfString:@"fts"].location != NSNotFound) ||
            ([t.lowerName rangeOfString:@"search"].location != NSNotFound);
        if (isSearchOrFTS) {
            NSString *spErr = nil;
            if (!MIExecSQL(db, @"SAVEPOINT fts_best_effort;", &spErr)) {
                [warnings addObject:[NSString stringWithFormat:@"FTS SAVEPOINT作成失敗 (%@): %@", t.name, spErr]];
                [logger log:@"[DB][FTS警告] %@", warnings.lastObject];
                continue;
            }
            BOOL ftsSuccess = NO;
            NSString *ftsNote = @"";
            MIColumnInfo *ftsItemCol = [t firstColumnMatchingAny:@[ @"item_pid", @"item_id", @"docid" ]];
            NSString *selectFtsSQL = ftsItemCol
                ? [NSString stringWithFormat:@"SELECT rowid, * FROM %@ WHERE %@ = ? LIMIT 1;", MIQuoteIdent(t.name), MIQuoteIdent(ftsItemCol.name)]
                : [NSString stringWithFormat:@"SELECT rowid, * FROM %@ WHERE rowid = ? LIMIT 1;", MIQuoteIdent(t.name)];

            sqlite3_stmt *fStmt = NULL;
            BOOL foundFtsTemplate = NO;
            int64_t tmplRowID = 0;
            NSMutableDictionary<NSString *, MIDBValue *> *ftsRow = nil;
            if (sqlite3_prepare_v2(db, selectFtsSQL.UTF8String, -1, &fStmt, NULL) == SQLITE_OK) {
                sqlite3_bind_int64(fStmt, 1, templateItemPID);
                if (sqlite3_step(fStmt) == SQLITE_ROW) {
                    foundFtsTemplate = YES;
                    tmplRowID = sqlite3_column_int64(fStmt, 0);
                    ftsRow = [NSMutableDictionary dictionary];
                    for (NSUInteger i = 0; i < t.columns.count; i++) {
                        [ftsRow setObject:[MIDBValue valueFromStatement:fStmt column:(int)(i + 1)]
                                   forKey:[t.columns objectAtIndex:i].lowerName];
                    }
                }
                sqlite3_finalize(fStmt);
            } else {
                ftsNote = [NSString stringWithFormat:@"prepare失敗(カスタムトークナイザ等): %s", sqlite3_errmsg(db)];
            }

            if (foundFtsTemplate && ftsRow) {
                for (MIColumnInfo *ci in t.columns) {
                    NSString *ln = ci.lowerName;
                    if (ftsItemCol && [ln isEqualToString:ftsItemCol.lowerName]) {
                        [ftsRow setObject:[MIDBValue intValue:newItemPID] forKey:ln];
                    } else if ([ln isEqualToString:@"title"] || [ln isEqualToString:@"item_title"]) {
                        [ftsRow setObject:[MIDBValue textValue:newTitle] forKey:ln];
                    } else if ([ln isEqualToString:@"artist"] || [ln isEqualToString:@"item_artist"]) {
                        [ftsRow setObject:[MIDBValue textValue:newArtist] forKey:ln];
                    } else if ([ln isEqualToString:@"album"] || [ln isEqualToString:@"album_title"]) {
                        [ftsRow setObject:[MIDBValue textValue:newAlbum] forKey:ln];
                    } else if ([ln isEqualToString:@"album_artist"]) {
                        [ftsRow setObject:[MIDBValue textValue:newAlbumArtist] forKey:ln];
                    }
                }
                NSMutableArray<NSString *> *fCols = [NSMutableArray array];
                NSMutableArray<NSString *> *fPlace = [NSMutableArray array];
                NSMutableArray<MIDBValue *> *fVals = [NSMutableArray array];
                if (!ftsItemCol || tmplRowID == templateItemPID) {
                    [fCols addObject:@"rowid"];
                    [fPlace addObject:@"?"];
                    [fVals addObject:[MIDBValue intValue:newItemPID]];
                }
                for (MIColumnInfo *ci in t.columns) {
                    [fCols addObject:MIQuoteIdent(ci.name)];
                    [fPlace addObject:@"?"];
                    [fVals addObject:([ftsRow objectForKey:ci.lowerName] ?: [MIDBValue nullValue])];
                }
                NSString *fInsSQL = [NSString stringWithFormat:@"INSERT INTO %@ (%@) VALUES (%@);",
                                     MIQuoteIdent(t.name),
                                     [fCols componentsJoinedByString:@", "],
                                     [fPlace componentsJoinedByString:@", "]];
                sqlite3_stmt *fiStmt = NULL;
                if (sqlite3_prepare_v2(db, fInsSQL.UTF8String, -1, &fiStmt, NULL) == SQLITE_OK) {
                    for (NSUInteger i = 0; i < fVals.count; i++) {
                        [[fVals objectAtIndex:i] bindToStatement:fiStmt index:(int)(i + 1)];
                    }
                    if (sqlite3_step(fiStmt) == SQLITE_DONE) {
                        ftsSuccess = YES;
                    } else {
                        ftsNote = [NSString stringWithFormat:@"INSERT step失敗: %s", sqlite3_errmsg(db)];
                    }
                    sqlite3_finalize(fiStmt);
                } else {
                    ftsNote = [NSString stringWithFormat:@"INSERT prepare失敗: %s", sqlite3_errmsg(db)];
                }
            } else if (ftsNote.length == 0) {
                ftsNote = @"テンプレート行なしのためスキップ";
            }

            if (ftsSuccess) {
                MIExecSQL(db, @"RELEASE SAVEPOINT fts_best_effort;", NULL);
                res.ftsUpdated = YES;
                [logger log:@"[DB] FTS/検索テーブル更新成功: %@", t.name];
            } else {
                MIExecSQL(db, @"ROLLBACK TO SAVEPOINT fts_best_effort;", NULL);
                MIExecSQL(db, @"RELEASE SAVEPOINT fts_best_effort;", NULL);
                NSString *w = [NSString stringWithFormat:@"FTS/検索テーブルベストエフォート失敗 (%@): %@", t.name, ftsNote];
                [warnings addObject:w];
                [logger log:@"[DB][FTS警告] %@ (メイン挿入は継続)", w];
            }
            continue;
        }

        MIColumnInfo *satItemFK = [t firstColumnMatchingAny:@[ @"item_pid", @"item_id" ]];
        if (!satItemFK && [t.lowerName hasPrefix:@"item_"]) {
            satItemFK = [t columnNamedInsensitive:@"pid"];
        }
        if (!satItemFK) {
            [untouchedTables addObject:t.name];
            [logger log:@"[DB] untouched global/other table: %@", t.name];
            continue;
        }

        // Unknown unexpected item_* satellite table: clone template rows if any
        NSMutableArray<NSMutableDictionary<NSString *, MIDBValue *> *> *satRows = [NSMutableArray array];
        NSString *satFetchSQL = [NSString stringWithFormat:@"SELECT * FROM %@ WHERE %@ = ?;",
                                 MIQuoteIdent(t.name), MIQuoteIdent(satItemFK.name)];
        sqlite3_stmt *satStmt = NULL;
        if (sqlite3_prepare_v2(db, satFetchSQL.UTF8String, -1, &satStmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(satStmt, 1, templateItemPID);
            while (sqlite3_step(satStmt) == SQLITE_ROW) {
                [satRows addObject:MIRowDictionaryFromStmt(satStmt, t.columns)];
            }
            sqlite3_finalize(satStmt);
        }
        if (!satRows.count) {
            [logger log:@"[DB] サテライト %@: テンプレート行なしのためスキップ", t.name];
            continue;
        }
        NSString *satDelErr = nil;
        if (!MIDeleteRowsIfPresentForKey(db, t, satItemFK.name, newItemPID, logger, &satDelErr)) {
            return failAndRollback(satDelErr);
        }
        MIColumnInfo *satPK = [t primaryKeyColumn];
        for (NSMutableDictionary<NSString *, MIDBValue *> *sRow in satRows) {
            NSMutableDictionary<NSString *, MIDBValue *> *cloned = [sRow mutableCopy];
            for (MIColumnInfo *ci in t.columns) {
                NSString *ln = ci.lowerName;
                if ([ln isEqualToString:satItemFK.lowerName]) {
                    [cloned setObject:[MIDBValue intValue:newItemPID] forKey:ln];
                } else if (satPK && [ln isEqualToString:satPK.lowerName]) {
                    [cloned setObject:[MIDBValue intValue:MIGenerateMimickedPIDForTable(db, t.name, satPK.name, nil, nil)] forKey:ln];
                } else if ([colPidMap objectForKey:ln]) {
                    [cloned setObject:[MIDBValue intValue:[[colPidMap objectForKey:ln] longLongValue]] forKey:ln];
                } else if ([t.singleUniqueColumnsLower containsObject:ln] && [ci isNumericLike]) {
                    [cloned setObject:[MIDBValue intValue:MIGenerateMimickedPIDForTable(db, t.name, ci.name, nil, nil)] forKey:ln];
                }
            }
            NSString *satInsErr = nil;
            if (!MIInsertRowIntoTable(db, t, cloned, NO, &satInsErr)) {
                return failAndRollback(satInsErr);
            }
        }
        [logger log:@"[DB] サテライト %@: %lu 行複製完了", t.name, (unsigned long)satRows.count];
    }

    // Final fixup after all satellite/entity_revision inserts (sync triggers on item_store/stats/video
    // overwrite item.in_my_library/remote_location_id and item_state flags during satellite inserts).
    // Step 1: UPDATE item first (may fire item_state_update_sync(item)).
    {
        NSMutableArray<NSDictionary *> *itemFixAssignments = [NSMutableArray array];
        [itemFixAssignments addObject:@{ @"col": @"in_my_library", @"val": [MIDBValue intValue:1] }];

        MIDBValue *baseVal = [newItemRow objectForKey:@"base_location_id"]
            ?: [MIDBValue intValue:(usedFallbackLocation ? 0 : tmpl.baseLocationID)];
        [itemFixAssignments addObject:@{ @"col": @"base_location_id", @"val": baseVal }];

        MIDBValue *remoteVal = [newItemRow objectForKey:@"remote_location_id"]
            ?: [MIDBValue intValue:tmpl.remoteLocationID];
        [itemFixAssignments addObject:@{ @"col": @"remote_location_id", @"val": remoteVal }];

        if ([newItemRow objectForKey:@"date_added"]) {
            [itemFixAssignments addObject:@{ @"col": @"date_added", @"val": [newItemRow objectForKey:@"date_added"] }];
        }
        if ([newItemRow objectForKey:@"date_downloaded"]) {
            [itemFixAssignments addObject:@{ @"col": @"date_downloaded", @"val": [newItemRow objectForKey:@"date_downloaded"] }];
        }

        int itemFixChanges = 0;
        NSString *itemFixErr = nil;
        if (!MIExecuteFinalFixupUpdate(db, itemTable, itemPK.name, newItemPID, itemFixAssignments, &itemFixChanges, &itemFixErr)) {
            return failAndRollback(itemFixErr);
        }
        [logger log:@"[DB] final fixup (1/2) item: changes=%d in_my_library=1 base_location_id=%lld remote_location_id=%lld",
         itemFixChanges, [baseVal intVal], [remoteVal intVal]];
    }

    // Step 2: UPDATE item_state last so item_state_update_sync(item) cannot clobber it.
    if (stateTable) {
        NSArray<NSDictionary *> *stateFixAssignments = @[
            @{ @"col": @"title", @"val": [MIDBValue textValue:newTitle] },
            @{ @"col": @"location", @"val": [MIDBValue textValue:targetLocation] },
            @{ @"col": @"is_protected", @"val": [MIDBValue intValue:0] },
            @{ @"col": @"is_library_added", @"val": [MIDBValue intValue:1] },
            @{ @"col": @"is_placeholder", @"val": [MIDBValue intValue:0] },
            @{ @"col": @"contains_downloaded_or_purchased_content", @"val": [MIDBValue intValue:1] },
            @{ @"col": @"has_non_purgeable_asset", @"val": [MIDBValue intValue:1] },
            @{ @"col": @"is_supported_type", @"val": [MIDBValue intValue:1] },
            @{ @"col": @"catalog_asset_requires_subscription", @"val": [MIDBValue intValue:0] },
            @{ @"col": @"has_redownloadable_catalog_asset", @"val": [MIDBValue intValue:0] }
        ];
        NSString *stateWhereCol = ([stateTable columnNamedInsensitive:@"item_pid"] ?: [stateTable primaryKeyColumn]).name ?: @"item_pid";
        int stateFixChanges = 0;
        NSString *stateFixErr = nil;
        if (!MIExecuteFinalFixupUpdate(db, stateTable, stateWhereCol, newItemPID, stateFixAssignments, &stateFixChanges, &stateFixErr)) {
            return failAndRollback(stateFixErr);
        }
        [logger log:@"[DB] final fixup (2/2) item_state: changes=%d title=\"%@\" location=\"%@\" is_protected=0 is_library_added=1",
         stateFixChanges, newTitle, targetLocation];
    }

    if (forceFailBeforeCommit) {
        return failAndRollback(@"テスト用強制エラー (commit直前ロールバック検証)");
    }

    // Verification SELECT inside the transaction BEFORE COMMIT
    NSMutableArray<NSDictionary *> *verCols = [NSMutableArray array];
    [verCols addObject:@{ @"k": @"item_pid", @"sql": [NSString stringWithFormat:@"i.%@", MIQuoteIdent(itemPK.name)] }];
    [verCols addObject:@{ @"k": @"extra_title", @"sql": [NSString stringWithFormat:@"e.%@", MIQuoteIdent(extraTitleCol.name)] }];
    [verCols addObject:@{ @"k": @"extra_location", @"sql": [NSString stringWithFormat:@"e.%@", MIQuoteIdent(extraLocCol.name)] }];

    MIColumnInfo *itemInMyLibCol = [itemTable columnNamedInsensitive:@"in_my_library"];
    MIColumnInfo *itemBaseLocCol = [itemTable columnNamedInsensitive:@"base_location_id"];
    MIColumnInfo *itemRemoteLocCol = [itemTable columnNamedInsensitive:@"remote_location_id"];
    if (itemInMyLibCol) {
        [verCols addObject:@{ @"k": @"item_in_my_library", @"sql": [NSString stringWithFormat:@"i.%@", MIQuoteIdent(itemInMyLibCol.name)] }];
    }
    if (itemBaseLocCol) {
        [verCols addObject:@{ @"k": @"item_base_location_id", @"sql": [NSString stringWithFormat:@"i.%@", MIQuoteIdent(itemBaseLocCol.name)] }];
    }
    if (itemRemoteLocCol) {
        [verCols addObject:@{ @"k": @"item_remote_location_id", @"sql": [NSString stringWithFormat:@"i.%@", MIQuoteIdent(itemRemoteLocCol.name)] }];
    }

    MIColumnInfo *stFKCol = stateTable ? ([stateTable columnNamedInsensitive:@"item_pid"] ?: [stateTable primaryKeyColumn]) : nil;
    MIColumnInfo *stTitleCol = stateTable ? [stateTable columnNamedInsensitive:@"title"] : nil;
    MIColumnInfo *stLocCol = stateTable ? [stateTable columnNamedInsensitive:@"location"] : nil;
    MIColumnInfo *stProtCol = stateTable ? [stateTable columnNamedInsensitive:@"is_protected"] : nil;
    MIColumnInfo *stLibCol = stateTable ? [stateTable columnNamedInsensitive:@"is_library_added"] : nil;
    BOOL joinItemState = (stateTable && stFKCol && stTitleCol && stLocCol && stProtCol && stLibCol);
    if (joinItemState) {
        [verCols addObject:@{ @"k": @"state_title", @"sql": [NSString stringWithFormat:@"s.%@", MIQuoteIdent(stTitleCol.name)] }];
        [verCols addObject:@{ @"k": @"state_location", @"sql": [NSString stringWithFormat:@"s.%@", MIQuoteIdent(stLocCol.name)] }];
        [verCols addObject:@{ @"k": @"state_is_protected", @"sql": [NSString stringWithFormat:@"s.%@", MIQuoteIdent(stProtCol.name)] }];
        [verCols addObject:@{ @"k": @"state_is_library_added", @"sql": [NSString stringWithFormat:@"s.%@", MIQuoteIdent(stLibCol.name)] }];
    }

    NSMutableArray<NSString *> *verSelectExprs = [NSMutableArray array];
    for (NSDictionary *vc in verCols) {
        [verSelectExprs addObject:[vc objectForKey:@"sql"]];
    }

    NSString *verifySQL = joinItemState
        ? [NSString stringWithFormat:@"SELECT %@ FROM %@ i JOIN %@ e ON i.%@ = e.%@ LEFT JOIN %@ s ON i.%@ = s.%@ WHERE i.%@ = ? LIMIT 1;",
           [verSelectExprs componentsJoinedByString:@", "],
           MIQuoteIdent(itemTable.name),
           MIQuoteIdent(extraTable.name),
           MIQuoteIdent(itemPK.name),
           MIQuoteIdent(extraPK.name),
           MIQuoteIdent(stateTable.name),
           MIQuoteIdent(itemPK.name),
           MIQuoteIdent(stFKCol.name),
           MIQuoteIdent(itemPK.name)]
        : [NSString stringWithFormat:@"SELECT %@ FROM %@ i JOIN %@ e ON i.%@ = e.%@ WHERE i.%@ = ? LIMIT 1;",
           [verSelectExprs componentsJoinedByString:@", "],
           MIQuoteIdent(itemTable.name),
           MIQuoteIdent(extraTable.name),
           MIQuoteIdent(itemPK.name),
           MIQuoteIdent(extraPK.name),
           MIQuoteIdent(itemPK.name)];

    sqlite3_stmt *vStmt = NULL;
    if (sqlite3_prepare_v2(db, verifySQL.UTF8String, -1, &vStmt, NULL) != SQLITE_OK) {
        return failAndRollback([NSString stringWithFormat:@"検証SELECT prepare失敗: %s", sqlite3_errmsg(db)]);
    }
    sqlite3_bind_int64(vStmt, 1, newItemPID);

    BOOL verified = NO;
    int64_t verPID = 0;
    NSString *verTitle = nil;
    NSString *verLoc = nil;
    NSMutableDictionary<NSString *, MIDBValue *> *verRow = [NSMutableDictionary dictionary];
    if (sqlite3_step(vStmt) == SQLITE_ROW) {
        for (NSUInteger i = 0; i < verCols.count; i++) {
            NSString *k = [[verCols objectAtIndex:i] objectForKey:@"k"];
            [verRow setObject:[MIDBValue valueFromStatement:vStmt column:(int)i] forKey:k];
        }
        verPID = [[verRow objectForKey:@"item_pid"] intVal];
        verTitle = [[verRow objectForKey:@"extra_title"] textVal] ?: @"";
        verLoc = [[verRow objectForKey:@"extra_location"] textVal] ?: @"";
        verified = (verPID == newItemPID && [verTitle isEqualToString:newTitle] && [verLoc isEqualToString:targetLocation]);

        if (verified && itemInMyLibCol) {
            MIDBValue *vLib = [verRow objectForKey:@"item_in_my_library"];
            if (!vLib || vLib.storageType == SQLITE_NULL || [vLib intVal] != 1) {
                verified = NO;
            }
        }
        if (verified && joinItemState) {
            MIDBValue *stT = [verRow objectForKey:@"state_title"];
            MIDBValue *stL = [verRow objectForKey:@"state_location"];
            MIDBValue *stP = [verRow objectForKey:@"state_is_protected"];
            MIDBValue *stA = [verRow objectForKey:@"state_is_library_added"];
            if (!stT || stT.storageType == SQLITE_NULL || ![stT.textVal isEqualToString:newTitle] ||
                !stL || stL.storageType == SQLITE_NULL || ![stL.textVal isEqualToString:targetLocation] ||
                !stP || stP.storageType == SQLITE_NULL || [stP intVal] != 0 ||
                !stA || stA.storageType == SQLITE_NULL || [stA intVal] != 1) {
                verified = NO;
            }
        }
    }
    sqlite3_finalize(vStmt);

    if (!verified) {
        NSString *failDetail = [NSString stringWithFormat:
            @"COMMIT前検証SELECT失敗 (pid=%lld extraTitle=%@ extraLoc=%@ stateTitle=%@ stateLoc=%@ is_protected=%@ is_library_added=%@ item.in_my_library=%@ base_location_id=%@ remote_location_id=%@)",
            verPID,
            MIFormatDBValue(verRow, @"extra_title"),
            MIFormatDBValue(verRow, @"extra_location"),
            MIFormatDBValue(verRow, @"state_title"),
            MIFormatDBValue(verRow, @"state_location"),
            MIFormatDBValue(verRow, @"state_is_protected"),
            MIFormatDBValue(verRow, @"state_is_library_added"),
            MIFormatDBValue(verRow, @"item_in_my_library"),
            MIFormatDBValue(verRow, @"item_base_location_id"),
            MIFormatDBValue(verRow, @"item_remote_location_id")];
        return failAndRollback(failDetail);
    }
    [logger log:@"[DB] 検証SELECT成功: pid=%lld title=%@ loc=%@ stateTitle=%@ stateLoc=%@ is_protected=%@ is_library_added=%@ in_my_library=%@ base_location_id=%@ remote_location_id=%@",
     verPID,
     MIFormatDBValue(verRow, @"extra_title"),
     MIFormatDBValue(verRow, @"extra_location"),
     MIFormatDBValue(verRow, @"state_title"),
     MIFormatDBValue(verRow, @"state_location"),
     MIFormatDBValue(verRow, @"state_is_protected"),
     MIFormatDBValue(verRow, @"state_is_library_added"),
     MIFormatDBValue(verRow, @"item_in_my_library"),
     MIFormatDBValue(verRow, @"item_base_location_id"),
     MIFormatDBValue(verRow, @"item_remote_location_id")];

    NSString *commitErr = nil;
    if (!MIExecSQL(db, @"COMMIT;", &commitErr)) {
        return failAndRollback([NSString stringWithFormat:@"COMMIT失敗: %@", commitErr]);
    }
    [logger log:@"[DB] COMMIT完了"];

    NSMutableArray<NSString *> *icLines = [NSMutableArray array];
    sqlite3_stmt *icStmt = NULL;
    if (sqlite3_prepare_v2(db, "PRAGMA integrity_check;", -1, &icStmt, NULL) == SQLITE_OK) {
        while (sqlite3_step(icStmt) == SQLITE_ROW) {
            const char *txt = (const char *)sqlite3_column_text(icStmt, 0);
            if (txt) [icLines addObject:[NSString stringWithUTF8String:txt]];
        }
        sqlite3_finalize(icStmt);
    }
    NSString *icResult = icLines.count ? [icLines componentsJoinedByString:@"; "] : @"(no result)";
    [logger log:@"[DB] PRAGMA integrity_check -> %@", icResult];

    sqlite3_close(db);

    res.succeeded = YES;
    res.itemPID = newItemPID;
    res.storedLocation = targetLocation;
    res.verifiedTitle = verTitle;
    res.integrityCheckResult = icResult;
    return res;
}

static BOOL MIDeleteAbortTxn(sqlite3 *db, MILogger *logger, NSString *msg, NSError **outErr) {
    int code = sqlite3_errcode(db);
    if (outErr) *outErr = MIDBError(code ?: 1, msg);
    [logger log:@"[Delete][エラー] %@ -> ROLLBACK", msg];
    MIExecSQL(db, @"ROLLBACK;", NULL);
    sqlite3_close(db);
    return NO;
}

+ (BOOL)deleteTrackWithItemPID:(int64_t)itemPID
                  databasePath:(NSString *)dbPath
         forceFailBeforeCommit:(BOOL)forceFailBeforeCommit
                        logger:(MILogger *)logger
                         error:(NSError **)error {
    if (itemPID == 0 || !dbPath.length) {
        if (error) *error = MIDBError(EINVAL, @"削除対象のitem_pidまたはDBパスが無効です");
        return NO;
    }

    sqlite3 *db = NULL;
    int rc = sqlite3_open_v2(dbPath.fileSystemRepresentation, &db, SQLITE_OPEN_READWRITE, NULL);
    if (rc != SQLITE_OK || !db) {
        if (error) *error = MIDBError(rc, [NSString stringWithFormat:@"削除用DBオープン失敗: %s", db ? sqlite3_errmsg(db) : "alloc"]);
        if (db) sqlite3_close(db);
        return NO;
    }
    sqlite3_busy_timeout(db, 5000);

    NSString *sqlErr = nil;
    if (!MIExecSQL(db, @"BEGIN IMMEDIATE;", &sqlErr)) {
        if (error) *error = MIDBError(sqlite3_errcode(db), sqlErr);
        sqlite3_close(db);
        return NO;
    }

    NSError *introErr = nil;
    NSArray<MITableSchema *> *tables = MIIntrospectDatabase(db, NO, &introErr);
    if (!tables) {
        return MIDeleteAbortTxn(db, logger, introErr.localizedDescription ?: @"スキーマ解析失敗", error);
    }

    // 1. Delete item row first (triggers such as item_state_delete_sync may run)
    MITableSchema *itemTable = MIFindTableIn(tables, @[ @"item", @"items" ]);
    MIColumnInfo *itemPK = itemTable ? ([itemTable primaryKeyColumn] ?: [itemTable firstColumnMatchingAny:@[ @"item_pid", @"pid", @"id" ]]) : nil;
    if (itemTable && itemPK) {
        NSString *delErr = nil;
        if (!MIDeleteRowsIfPresentForKey(db, itemTable, itemPK.name, itemPID, nil, &delErr)) {
            return MIDeleteAbortTxn(db, logger, delErr, error);
        }
    }

    // 2. Delete all item_pid / item_id satellites (virtual/FTS isolated in SAVEPOINT)
    NSSet<NSString *> *knownItemSatTables = [NSSet setWithObjects:
        @"item_extra", @"item_playback", @"item_search", @"item_state", @"item_stats",
        @"item_store", @"item_video", @"chapter", @"lyrics", @"container_item", @"booklet", @"item_kvs", nil];
    for (MITableSchema *t in tables) {
        if (itemTable && [t.lowerName isEqualToString:itemTable.lowerName]) continue;
        MIColumnInfo *fkCol = [t firstColumnMatchingAny:@[ @"item_pid", @"item_id" ]];
        if (!fkCol && [t.lowerName hasPrefix:@"item_"]) {
            fkCol = [t columnNamedInsensitive:@"pid"];
        }
        if (!fkCol && ![knownItemSatTables containsObject:t.lowerName]) continue;
        if (!fkCol) continue;

        BOOL isFTS = t.isVirtual || ([t.lowerName rangeOfString:@"fts"].location != NSNotFound) || ([t.lowerName rangeOfString:@"search"].location != NSNotFound && ![t.lowerName isEqualToString:@"item_search"]);
        if (isFTS) {
            if (MIExecSQL(db, @"SAVEPOINT del_fts_sp;", NULL)) {
                NSString *dErr = nil;
                if (MIDeleteRowsIfPresentForKey(db, t, fkCol.name, itemPID, nil, &dErr)) {
                    MIExecSQL(db, @"RELEASE SAVEPOINT del_fts_sp;", NULL);
                } else {
                    MIExecSQL(db, @"ROLLBACK TO SAVEPOINT del_fts_sp;", NULL);
                    MIExecSQL(db, @"RELEASE SAVEPOINT del_fts_sp;", NULL);
                }
            }
            continue;
        }

        NSString *satErr = nil;
        if (!MIDeleteRowsIfPresentForKey(db, t, fkCol.name, itemPID, nil, &satErr)) {
            return MIDeleteAbortTxn(db, logger, satErr, error);
        }
    }

    // 3. Delete entity_revision rows for entity_pid = itemPID
    MITableSchema *revTable = MIFindTableIn(tables, @[ @"entity_revision" ]);
    if (revTable) {
        MIColumnInfo *epCol = [revTable columnNamedInsensitive:@"entity_pid"];
        if (epCol) {
            NSString *revErr = nil;
            if (!MIDeleteRowsIfPresentForKey(db, revTable, epCol.name, itemPID, nil, &revErr)) {
                return MIDeleteAbortTxn(db, logger, revErr, error);
            }
        }
    }

    // 4. Clean up artwork_token / best_artwork_token for itemPID inside SAVEPOINT
    MITableSchema *artTokenTable = MIFindTableIn(tables, @[ @"artwork_token" ]);
    MITableSchema *bestArtTable = MIFindTableIn(tables, @[ @"best_artwork_token" ]);
    MITableSchema *artTable = MIFindTableIn(tables, @[ @"artwork" ]);
    if ((artTokenTable || bestArtTable) && MIExecSQL(db, @"SAVEPOINT del_art_sp;", NULL)) {
        NSMutableArray<NSString *> *itemTokens = [NSMutableArray array];
        if (artTokenTable) {
            for (NSDictionary *r in MIFetchRowsWherePID(db, artTokenTable, @"entity_pid", itemPID, nil)) {
                NSString *t = [[r objectForKey:@"artwork_token"] textVal];
                if (t.length && ![itemTokens containsObject:t]) [itemTokens addObject:t];
            }
            MIDeleteRowsIfPresentForKey(db, artTokenTable, @"entity_pid", itemPID, nil, NULL);
        }
        if (bestArtTable) {
            MIDeleteRowsIfPresentForKey(db, bestArtTable, @"entity_pid", itemPID, nil, NULL);
        }
        if (artTable && artTokenTable && itemTokens.count) {
            MIColumnInfo *atCol = [artTokenTable columnNamedInsensitive:@"artwork_token"];
            MIColumnInfo *aCol = [artTable columnNamedInsensitive:@"artwork_token"];
            if (atCol && aCol) {
                for (NSString *tok in itemTokens) {
                    NSString *orphanSQL = [NSString stringWithFormat:@"DELETE FROM %@ WHERE %@ = ? AND NOT EXISTS (SELECT 1 FROM %@ WHERE %@ = ?);",
                                           MIQuoteIdent(artTable.name), MIQuoteIdent(aCol.name),
                                           MIQuoteIdent(artTokenTable.name), MIQuoteIdent(atCol.name)];
                    sqlite3_stmt *os = NULL;
                    if (sqlite3_prepare_v2(db, orphanSQL.UTF8String, -1, &os, NULL) == SQLITE_OK) {
                        sqlite3_bind_text(os, 1, tok.UTF8String, -1, SQLITE_TRANSIENT);
                        sqlite3_bind_text(os, 2, tok.UTF8String, -1, SQLITE_TRANSIENT);
                        sqlite3_step(os);
                        sqlite3_finalize(os);
                    }
                }
            }
        }
        MIExecSQL(db, @"RELEASE SAVEPOINT del_art_sp;", NULL);
    }

    if (forceFailBeforeCommit) {
        return MIDeleteAbortTxn(db, logger, @"削除ロールバック検証用強制エラー", error);
    }

    if (itemTable && itemPK) {
        NSString *chkSQL = [NSString stringWithFormat:@"SELECT COUNT(*) FROM %@ WHERE %@ = ?;",
                            MIQuoteIdent(itemTable.name), MIQuoteIdent(itemPK.name)];
        sqlite3_stmt *cs = NULL;
        int64_t rem = -1;
        if (sqlite3_prepare_v2(db, chkSQL.UTF8String, -1, &cs, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(cs, 1, itemPID);
            if (sqlite3_step(cs) == SQLITE_ROW) rem = sqlite3_column_int64(cs, 0);
            sqlite3_finalize(cs);
        }
        if (rem != 0) {
            return MIDeleteAbortTxn(db, logger, [NSString stringWithFormat:@"削除後検証失敗 (remaining=%lld)", (long long)rem], error);
        }
    }

    NSString *commitErr = nil;
    if (!MIExecSQL(db, @"COMMIT;", &commitErr)) {
        return MIDeleteAbortTxn(db, logger, commitErr ?: @"削除COMMIT失敗", error);
    }
    MIExecSQL(db, @"PRAGMA integrity_check;", NULL);
    sqlite3_close(db);
    [logger log:@"[Delete] DBレコード削除完了: item_pid=%lld", itemPID];
    return YES;
}

static NSDictionary<NSString *, NSString *> *MILoadColumnMapViaSelectZero(sqlite3 *db, NSString *tableName, BOOL *outOK) {
    if (outOK) *outOK = NO;
    NSMutableDictionary<NSString *, NSString *> *cols = [NSMutableDictionary dictionary];
    if (!tableName.length) return cols;

    NSString *sql = [NSString stringWithFormat:@"SELECT * FROM %@ LIMIT 0;", MIQuoteIdent(tableName)];
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) != SQLITE_OK) {
        return cols;
    }
    int count = sqlite3_column_count(stmt);
    for (int i = 0; i < count; i++) {
        const char *cname = sqlite3_column_name(stmt, i);
        if (cname) {
            NSString *actual = [NSString stringWithUTF8String:cname];
            [cols setObject:actual forKey:actual.lowercaseString];
        }
    }
    sqlite3_finalize(stmt);
    if (outOK) *outOK = (count > 0);
    return cols;
}

static NSString *MIFirstMatchingColumn(NSDictionary<NSString *, NSString *> *colMap, NSArray<NSString *> *candidates) {
    for (NSString *cand in candidates) {
        NSString *hit = [colMap objectForKey:cand.lowercaseString];
        if (hit.length) return hit;
    }
    return nil;
}

static BOOL MICheckArtworkTokensForEntity(sqlite3 *db,
                                          NSString * _Nullable artTokenTable,
                                          NSDictionary<NSString *, NSString *> *artTokenCols,
                                          NSString * _Nullable bestArtTable,
                                          NSDictionary<NSString *, NSString *> *bestArtCols,
                                          int64_t entityPID,
                                          NSMutableArray<NSString *> * _Nullable outTokens) {
    BOOL found = NO;
    if (artTokenTable.length) {
        NSString *epCol = [artTokenCols objectForKey:@"entity_pid"];
        NSString *tokCol = [artTokenCols objectForKey:@"artwork_token"];
        if (epCol.length && tokCol.length) {
            NSString *sql = [NSString stringWithFormat:@"SELECT %@ FROM %@ WHERE %@ = ?;",
                             MIQuoteIdent(tokCol), MIQuoteIdent(artTokenTable), MIQuoteIdent(epCol)];
            sqlite3_stmt *stmt = NULL;
            if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) == SQLITE_OK) {
                sqlite3_bind_int64(stmt, 1, entityPID);
                while (sqlite3_step(stmt) == SQLITE_ROW) {
                    const unsigned char *txt = sqlite3_column_text(stmt, 0);
                    if (txt && txt[0] != '\0') {
                        NSString *t = [NSString stringWithUTF8String:(const char *)txt];
                        if (t.length > 0) {
                            found = YES;
                            if (outTokens && ![outTokens containsObject:t]) [outTokens addObject:t];
                        }
                    }
                }
                sqlite3_finalize(stmt);
            }
        }
    }
    if (bestArtTable.length) {
        NSString *epCol = [bestArtCols objectForKey:@"entity_pid"];
        NSString *availCol = [bestArtCols objectForKey:@"available_artwork_token"];
        if (epCol.length && availCol.length) {
            NSString *sql = [NSString stringWithFormat:@"SELECT %@ FROM %@ WHERE %@ = ?;",
                             MIQuoteIdent(availCol), MIQuoteIdent(bestArtTable), MIQuoteIdent(epCol)];
            sqlite3_stmt *stmt = NULL;
            if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) == SQLITE_OK) {
                sqlite3_bind_int64(stmt, 1, entityPID);
                while (sqlite3_step(stmt) == SQLITE_ROW) {
                    const unsigned char *txt = sqlite3_column_text(stmt, 0);
                    if (txt && txt[0] != '\0') {
                        NSString *t = [NSString stringWithUTF8String:(const char *)txt];
                        if (t.length > 0) {
                            found = YES;
                            if (outTokens && ![outTokens containsObject:t]) [outTokens addObject:t];
                        }
                    }
                }
                sqlite3_finalize(stmt);
            }
        }
    }
    return found;
}

static void MIInspectArtworkStatusForTrack(sqlite3 *db,
                                         NSString * _Nullable artTokenTable,
                                         NSDictionary<NSString *, NSString *> *artTokenCols,
                                         NSString * _Nullable bestArtTable,
                                         NSDictionary<NSString *, NSString *> *bestArtCols,
                                         NSString * _Nullable artTable,
                                         NSString * _Nullable artTableTokCol,
                                         int64_t pid,
                                         int64_t albumPID,
                                         NSString * _Nullable legacyCacheID,
                                         BOOL *outHasArtwork,
                                         BOOL *outHasArtworkFileRow,
                                         BOOL *outHasAlbumArtwork) {
    BOOL hasArtwork = NO;
    BOOL hasArtworkFileRow = NO;
    BOOL hasAlbumArtwork = NO;

    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    BOOL hasItemToken = MICheckArtworkTokensForEntity(db, artTokenTable, artTokenCols,
                                                      bestArtTable, bestArtCols,
                                                      pid, tokens);
    if (hasItemToken) {
        hasArtwork = YES;
    } else if (!artTokenTable.length && !bestArtTable.length &&
               legacyCacheID.length > 0 && ![legacyCacheID isEqualToString:@"0"]) {
        hasArtwork = YES;
    }

    if (artTable.length && artTableTokCol.length && tokens.count > 0) {
        NSString *aSQL = [NSString stringWithFormat:@"SELECT COUNT(*) FROM %@ WHERE %@ = ?;",
                          MIQuoteIdent(artTable), MIQuoteIdent(artTableTokCol)];
        for (NSString *tok in tokens) {
            sqlite3_stmt *aStmt = NULL;
            if (sqlite3_prepare_v2(db, aSQL.UTF8String, -1, &aStmt, NULL) == SQLITE_OK) {
                sqlite3_bind_text(aStmt, 1, tok.UTF8String, -1, SQLITE_TRANSIENT);
                if (sqlite3_step(aStmt) == SQLITE_ROW && sqlite3_column_int64(aStmt, 0) > 0) {
                    hasArtworkFileRow = YES;
                }
                sqlite3_finalize(aStmt);
            }
            if (hasArtworkFileRow) break;
        }
    }

    if (!hasArtwork && albumPID > 0) {
        hasAlbumArtwork = MICheckArtworkTokensForEntity(db, artTokenTable, artTokenCols,
                                                        bestArtTable, bestArtCols,
                                                        albumPID, nil);
    }

    if (outHasArtwork) *outHasArtwork = hasArtwork;
    if (outHasArtworkFileRow) *outHasArtworkFileRow = hasArtworkFileRow;
    if (outHasAlbumArtwork) *outHasAlbumArtwork = hasAlbumArtwork;
}

static BOOL MIIsMusicImporterLocationFilename(NSString *loc) {
    if (!loc.length || [loc hasSuffix:@"/"]) return NO;
    NSString *base = [loc lastPathComponent];
    if (!base.length) return NO;
    NSString *ext = [base pathExtension].lowercaseString;
    if (!([ext isEqualToString:@"mp3"] || [ext isEqualToString:@"m4a"] || [ext isEqualToString:@"aac"])) {
        return NO;
    }
    NSString *stem = [base stringByDeletingPathExtension];
    if (stem.length != 8) return NO;
    for (NSUInteger i = 0; i < 8; i++) {
        unichar c = [stem characterAtIndex:i];
        if (c < 'A' || c > 'Z') return NO;
    }
    return YES;
}

static int64_t MIUnixEpochFromML3Timestamp(double raw) {
    if (raw <= 10000000.0) return 0;
    if (raw > 1.2e12) return (int64_t)llround(raw / 1000.0);
    if (raw > 1.0e11) return (int64_t)llround((raw / 1000.0) + 978307200.0);
    if (raw >= 3.0e9) return (int64_t)llround(raw - 2082844800.0);
    if (raw > 1.3e9) return (int64_t)llround(raw);
    return (int64_t)llround(raw + 978307200.0);
}

static NSString * _Nullable MIResolveCandidateFilePathReadOnly(NSString *mediaRoot,
                                                                NSString *controlDir,
                                                                NSString * _Nullable baseLocPath,
                                                                NSString * _Nullable remoteLocPath,
                                                                NSString *storedLocation) {
    if (!storedLocation.length) return nil;
    NSMutableArray<NSString *> *cands = [NSMutableArray array];
    if ([storedLocation hasPrefix:@"/"]) {
        MIAddUniqueCandidate(cands, storedLocation);
    }

    NSString *relLoc = storedLocation;
    while ([relLoc hasPrefix:@"/"]) relLoc = [relLoc substringFromIndex:1];
    NSString *baseName = [relLoc lastPathComponent];

    NSArray<NSString *> *basePaths = @[ baseLocPath ?: @"", remoteLocPath ?: @"" ];
    for (NSString *bpRaw in basePaths) {
        NSString *bp = bpRaw;
        while (bp.length > 1 && [bp hasSuffix:@"/"]) {
            bp = [bp substringToIndex:bp.length - 1];
        }
        if (!bp.length) continue;
        if ([bp hasPrefix:@"/"]) {
            if (relLoc.length) MIAddUniqueCandidate(cands, [bp stringByAppendingPathComponent:relLoc]);
            if (baseName.length) MIAddUniqueCandidate(cands, [bp stringByAppendingPathComponent:baseName]);
        } else {
            if (relLoc.length) MIAddUniqueCandidate(cands, [mediaRoot stringByAppendingPathComponent:relLoc]);
            NSString *blMedia = [mediaRoot stringByAppendingPathComponent:bp];
            if (relLoc.length) MIAddUniqueCandidate(cands, [blMedia stringByAppendingPathComponent:relLoc]);
            if (baseName.length) MIAddUniqueCandidate(cands, [blMedia stringByAppendingPathComponent:baseName]);
            NSString *blCtrl = [controlDir stringByAppendingPathComponent:bp];
            if (relLoc.length) MIAddUniqueCandidate(cands, [blCtrl stringByAppendingPathComponent:relLoc]);
            if (baseName.length) MIAddUniqueCandidate(cands, [blCtrl stringByAppendingPathComponent:baseName]);
        }
    }

    if (relLoc.length) {
        MIAddUniqueCandidate(cands, [mediaRoot stringByAppendingPathComponent:relLoc]);
        MIAddUniqueCandidate(cands, [[mediaRoot stringByAppendingPathComponent:@"Music"] stringByAppendingPathComponent:relLoc]);
        MIAddUniqueCandidate(cands, [[controlDir stringByAppendingPathComponent:@"Music"] stringByAppendingPathComponent:relLoc]);
        MIAddUniqueCandidate(cands, [controlDir stringByAppendingPathComponent:relLoc]);
    }

    for (NSString *cand in cands) {
        struct stat st;
        if (stat(cand.fileSystemRepresentation, &st) == 0 && S_ISREG(st.st_mode)) {
            return cand;
        }
    }
    return nil;
}

static NSDictionary<NSString *, NSString *> *MILoadDiagnosticTableMap(sqlite3 *db, NSError **error) {
    NSMutableDictionary<NSString *, NSString *> *tableMap = [NSMutableDictionary dictionary];
    const char *tblSQL =
        "SELECT name FROM sqlite_master "
        "WHERE type = 'table' "
        "AND lower(name) IN ('item', 'item_extra', 'item_state', 'item_store', 'item_artist', 'album_artist', 'album', 'base_location', 'artwork_token', 'best_artwork_token', 'artwork');";
    sqlite3_stmt *tStmt = NULL;
    int rc = sqlite3_prepare_v2(db, tblSQL, -1, &tStmt, NULL);
    if (rc != SQLITE_OK) {
        if (error) *error = MIDBError(rc, [NSString stringWithFormat:@"データベース構造の読み取りに失敗しました: %s", sqlite3_errmsg(db)]);
        return nil;
    }
    while (sqlite3_step(tStmt) == SQLITE_ROW) {
        const unsigned char *cname = sqlite3_column_text(tStmt, 0);
        if (cname) {
            NSString *actual = [NSString stringWithUTF8String:(const char *)cname];
            [tableMap setObject:actual forKey:actual.lowercaseString];
        }
    }
    sqlite3_finalize(tStmt);
    return [tableMap copy];
}

+ (nullable NSDictionary<NSNumber *, NSDictionary *> *)inspectHistoryItemPIDs:(NSArray<NSNumber *> *)itemPIDs
                                                              inDatabaseAtPath:(NSString *)dbPath
                                                                   tempCopyDir:(nullable NSString *)tempCopyDir
                                                                         error:(NSError * _Nullable * _Nullable)error {
    if (!dbPath.length) {
        if (error) *error = MIDBError(EINVAL, @"データベースのパスが指定されていません。");
        return nil;
    }

    NSString *openPath = dbPath;
    NSString *createdTempSubdir = nil;
    if (tempCopyDir.length > 0) {
        if (!MICopyReadOnlySnapshot(dbPath, tempCopyDir, &createdTempSubdir, &openPath, error)) {
            return nil;
        }
    }

    sqlite3 *db = NULL;
    int rc = sqlite3_open_v2(openPath.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY, NULL);
    if (rc != SQLITE_OK || !db) {
        if (error) {
            *error = MIDBError(rc, [NSString stringWithFormat:@"データベースを読み取り専用で開けませんでした (%d): %s",
                                    rc, db ? sqlite3_errmsg(db) : "alloc"]);
        }
        if (db) sqlite3_close(db);
        if (createdTempSubdir) [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
        return nil;
    }

    sqlite3_busy_timeout(db, 3000);

    NSDictionary<NSString *, NSString *> *tableMap = MILoadDiagnosticTableMap(db, error);
    if (!tableMap) {
        sqlite3_close(db);
        if (createdTempSubdir) [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
        return nil;
    }

    NSString *itemTable = [tableMap objectForKey:@"item"];
    if (!itemTable.length) {
        if (error) *error = MIDBError(ENOENT, @"ミュージックライブラリの構造を確認できませんでした（item テーブルが見つかりません）。");
        sqlite3_close(db);
        if (createdTempSubdir) [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
        return nil;
    }

    BOOL itemOK = NO;
    NSDictionary<NSString *, NSString *> *itemCols = MILoadColumnMapViaSelectZero(db, itemTable, &itemOK);
    NSString *itemPKCol = MIFirstMatchingColumn(itemCols, @[ @"item_pid", @"pid", @"id" ]);
    if (!itemOK || !itemPKCol.length) {
        if (error) *error = MIDBError(EINVAL, @"item テーブルのキー列を読み取れませんでした。");
        sqlite3_close(db);
        if (createdTempSubdir) [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
        return nil;
    }
    NSString *itemAlbumCol = [itemCols objectForKey:@"album_pid"];

    NSString *extraTable = [tableMap objectForKey:@"item_extra"];
    NSDictionary<NSString *, NSString *> *extraCols = extraTable.length ? MILoadColumnMapViaSelectZero(db, extraTable, NULL) : @{};
    NSString *extraPKCol = MIFirstMatchingColumn(extraCols, @[ @"item_pid", @"pid", @"id" ]);
    NSString *extraCacheCol = [extraCols objectForKey:@"artwork_cache_id"];

    NSString *artTokenTable = [tableMap objectForKey:@"artwork_token"];
    NSDictionary<NSString *, NSString *> *artTokenCols = artTokenTable.length ? MILoadColumnMapViaSelectZero(db, artTokenTable, NULL) : @{};

    NSString *bestArtTable = [tableMap objectForKey:@"best_artwork_token"];
    NSDictionary<NSString *, NSString *> *bestArtCols = bestArtTable.length ? MILoadColumnMapViaSelectZero(db, bestArtTable, NULL) : @{};

    NSString *artTable = [tableMap objectForKey:@"artwork"];
    NSDictionary<NSString *, NSString *> *artCols = artTable.length ? MILoadColumnMapViaSelectZero(db, artTable, NULL) : @{};
    NSString *artTableTokCol = [artCols objectForKey:@"artwork_token"];

    NSMutableDictionary<NSNumber *, NSDictionary *> *results = [NSMutableDictionary dictionary];
    for (NSNumber *pidNum in itemPIDs) {
        int64_t pid = [pidNum longLongValue];
        BOOL dbRowExists = NO;
        BOOL itemExtraExists = NO;
        BOOL hasArtwork = NO;
        BOOL hasArtworkFileRow = NO;
        BOOL hasAlbumArtwork = NO;
        int64_t albumPID = 0;

        NSString *itemSQL = itemAlbumCol.length
            ? [NSString stringWithFormat:@"SELECT %@, COALESCE(%@, 0) FROM %@ WHERE %@ = ? LIMIT 1;",
               MIQuoteIdent(itemPKCol), MIQuoteIdent(itemAlbumCol), MIQuoteIdent(itemTable), MIQuoteIdent(itemPKCol)]
            : [NSString stringWithFormat:@"SELECT %@ FROM %@ WHERE %@ = ? LIMIT 1;",
               MIQuoteIdent(itemPKCol), MIQuoteIdent(itemTable), MIQuoteIdent(itemPKCol)];
        sqlite3_stmt *iStmt = NULL;
        if (sqlite3_prepare_v2(db, itemSQL.UTF8String, -1, &iStmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(iStmt, 1, pid);
            if (sqlite3_step(iStmt) == SQLITE_ROW) {
                dbRowExists = YES;
                if (itemAlbumCol.length) {
                    albumPID = sqlite3_column_int64(iStmt, 1);
                }
            }
            sqlite3_finalize(iStmt);
        }

        NSString *legacyCacheID = nil;
        if (extraTable.length && extraPKCol.length) {
            NSString *exSQL = extraCacheCol.length
                ? [NSString stringWithFormat:@"SELECT COALESCE(%@, '') FROM %@ WHERE %@ = ? LIMIT 1;",
                   MIQuoteIdent(extraCacheCol), MIQuoteIdent(extraTable), MIQuoteIdent(extraPKCol)]
                : [NSString stringWithFormat:@"SELECT 1 FROM %@ WHERE %@ = ? LIMIT 1;",
                   MIQuoteIdent(extraTable), MIQuoteIdent(extraPKCol)];
            sqlite3_stmt *eStmt = NULL;
            if (sqlite3_prepare_v2(db, exSQL.UTF8String, -1, &eStmt, NULL) == SQLITE_OK) {
                sqlite3_bind_int64(eStmt, 1, pid);
                if (sqlite3_step(eStmt) == SQLITE_ROW) {
                    itemExtraExists = YES;
                    if (extraCacheCol.length) {
                        const unsigned char *ct = sqlite3_column_text(eStmt, 0);
                        if (ct) legacyCacheID = [NSString stringWithUTF8String:(const char *)ct];
                    }
                }
                sqlite3_finalize(eStmt);
            }
        }

        if (dbRowExists) {
            MIInspectArtworkStatusForTrack(db, artTokenTable, artTokenCols,
                                           bestArtTable, bestArtCols,
                                           artTable, artTableTokCol,
                                           pid, albumPID, legacyCacheID,
                                           &hasArtwork, &hasArtworkFileRow, &hasAlbumArtwork);
        }

        NSMutableDictionary *entryDict = [NSMutableDictionary dictionary];
        [entryDict setObject:[NSNumber numberWithBool:dbRowExists] forKey:@"dbRowExists"];
        [entryDict setObject:[NSNumber numberWithBool:itemExtraExists] forKey:@"itemExtraExists"];
        [entryDict setObject:[NSNumber numberWithBool:hasArtwork] forKey:@"hasArtwork"];
        [entryDict setObject:[NSNumber numberWithBool:hasArtworkFileRow] forKey:@"hasArtworkFileRow"];
        [entryDict setObject:[NSNumber numberWithBool:(artTable.length > 0)] forKey:@"artworkTablePresent"];
        [entryDict setObject:[NSNumber numberWithBool:hasAlbumArtwork] forKey:@"hasAlbumArtwork"];
        [entryDict setObject:[NSNumber numberWithLongLong:albumPID] forKey:@"albumPID"];
        [results setObject:[entryDict copy] forKey:pidNum];
    }

    sqlite3_close(db);
    if (createdTempSubdir) {
        [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
    }
    return [results copy];
}

+ (nullable NSArray<NSDictionary *> *)detectImportCandidateTracksInDatabaseAtPath:(NSString *)dbPath
                                                                      tempCopyDir:(nullable NSString *)tempCopyDir
                                                                        mediaRoot:(nullable NSString *)mediaRoot
                                                                            error:(NSError * _Nullable * _Nullable)error {
    if (!dbPath.length) {
        if (error) *error = MIDBError(EINVAL, @"データベースのパスが指定されていません。");
        return nil;
    }

    NSString *resolvedMediaRoot = mediaRoot.length ? mediaRoot : MIMediaRootFromDBPath(dbPath);
    NSString *controlDir = MIControlDirFromDBPath(dbPath);

    NSString *openPath = dbPath;
    NSString *createdTempSubdir = nil;
    if (tempCopyDir.length > 0) {
        if (!MICopyReadOnlySnapshot(dbPath, tempCopyDir, &createdTempSubdir, &openPath, error)) {
            return nil;
        }
    }

    sqlite3 *db = NULL;
    int rc = sqlite3_open_v2(openPath.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY, NULL);
    if (rc != SQLITE_OK || !db) {
        if (error) {
            *error = MIDBError(rc, [NSString stringWithFormat:@"データベースを読み取り専用で開けませんでした (%d): %s",
                                    rc, db ? sqlite3_errmsg(db) : "alloc"]);
        }
        if (db) sqlite3_close(db);
        if (createdTempSubdir) [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
        return nil;
    }

    sqlite3_busy_timeout(db, 3000);

    NSDictionary<NSString *, NSString *> *tableMap = MILoadDiagnosticTableMap(db, error);
    if (!tableMap) {
        sqlite3_close(db);
        if (createdTempSubdir) [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
        return nil;
    }

    NSString *itemTable = [tableMap objectForKey:@"item"];
    if (!itemTable.length) {
        if (error) *error = MIDBError(ENOENT, @"ミュージックライブラリの構造を確認できませんでした（item テーブルが見つかりません）。");
        sqlite3_close(db);
        if (createdTempSubdir) [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
        return nil;
    }

    BOOL itemOK = NO;
    NSDictionary<NSString *, NSString *> *itemCols = MILoadColumnMapViaSelectZero(db, itemTable, &itemOK);
    NSString *itemPKCol = MIFirstMatchingColumn(itemCols, @[ @"item_pid", @"pid", @"id" ]);
    if (!itemOK || !itemPKCol.length) {
        if (error) *error = MIDBError(EINVAL, @"item テーブルのキー列を読み取れませんでした。");
        sqlite3_close(db);
        if (createdTempSubdir) [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
        return nil;
    }

    NSString *itemInLibCol = [itemCols objectForKey:@"in_my_library"];
    NSString *itemAlbumCol = [itemCols objectForKey:@"album_pid"];
    NSString *itemArtistCol = [itemCols objectForKey:@"item_artist_pid"];
    NSString *itemAlbArtistCol = [itemCols objectForKey:@"album_artist_pid"];
    NSString *itemDateAddedCol = [itemCols objectForKey:@"date_added"];
    NSString *itemBaseLocCol = [itemCols objectForKey:@"base_location_id"];
    NSString *itemRemoteLocCol = [itemCols objectForKey:@"remote_location_id"];
    NSString *itemProtCol = MIFirstMatchingColumn(itemCols, @[ @"is_protected", @"protection_type" ]);

    NSString *extraTable = [tableMap objectForKey:@"item_extra"];
    NSDictionary<NSString *, NSString *> *extraCols = extraTable.length ? MILoadColumnMapViaSelectZero(db, extraTable, NULL) : @{};
    NSString *extraPKCol = MIFirstMatchingColumn(extraCols, @[ @"item_pid", @"pid", @"id" ]);
    NSString *extraTitleCol = [extraCols objectForKey:@"title"];
    NSString *extraLocCol = [extraCols objectForKey:@"location"];
    NSString *extraCacheCol = [extraCols objectForKey:@"artwork_cache_id"];
    NSString *extraProtCol = MIFirstMatchingColumn(extraCols, @[ @"protection_type", @"is_protected" ]);

    NSString *stateTable = [tableMap objectForKey:@"item_state"];
    NSDictionary<NSString *, NSString *> *stateCols = stateTable.length ? MILoadColumnMapViaSelectZero(db, stateTable, NULL) : @{};
    NSString *statePKCol = MIFirstMatchingColumn(stateCols, @[ @"item_pid", @"pid", @"id" ]);
    NSString *stateProtCol = MIFirstMatchingColumn(stateCols, @[ @"is_protected", @"protection_type" ]);
    NSString *stateTitleCol = [stateCols objectForKey:@"title"];
    NSString *stateLocCol = [stateCols objectForKey:@"location"];

    NSString *storeTable = [tableMap objectForKey:@"item_store"];
    NSDictionary<NSString *, NSString *> *storeCols = storeTable.length ? MILoadColumnMapViaSelectZero(db, storeTable, NULL) : @{};
    NSString *storePKCol = MIFirstMatchingColumn(storeCols, @[ @"item_pid", @"pid", @"id" ]);
    NSString *storeProtCol = [storeCols objectForKey:@"is_protected"];
    NSString *storeSubCol = [storeCols objectForKey:@"is_subscription"];

    NSString *artistTable = [tableMap objectForKey:@"item_artist"];
    NSDictionary<NSString *, NSString *> *artistCols = artistTable.length ? MILoadColumnMapViaSelectZero(db, artistTable, NULL) : @{};
    NSString *artistPKCol = MIFirstMatchingColumn(artistCols, @[ @"item_artist_pid", @"pid", @"id" ]);
    NSString *artistNameCol = [artistCols objectForKey:@"item_artist"];

    NSString *albArtistTable = [tableMap objectForKey:@"album_artist"];
    NSDictionary<NSString *, NSString *> *albArtistCols = albArtistTable.length ? MILoadColumnMapViaSelectZero(db, albArtistTable, NULL) : @{};
    NSString *albArtistPKCol = MIFirstMatchingColumn(albArtistCols, @[ @"album_artist_pid", @"pid", @"id" ]);
    NSString *albArtistNameCol = [albArtistCols objectForKey:@"album_artist"];

    NSString *albumTable = [tableMap objectForKey:@"album"];
    NSDictionary<NSString *, NSString *> *albumCols = albumTable.length ? MILoadColumnMapViaSelectZero(db, albumTable, NULL) : @{};
    NSString *albumPKCol = MIFirstMatchingColumn(albumCols, @[ @"album_pid", @"pid", @"id" ]);
    NSString *albumNameCol = [albumCols objectForKey:@"album"];

    NSString *baseLocTable = [tableMap objectForKey:@"base_location"];
    NSDictionary<NSString *, NSString *> *baseLocCols = baseLocTable.length ? MILoadColumnMapViaSelectZero(db, baseLocTable, NULL) : @{};
    NSString *baseLocPKCol = [baseLocCols objectForKey:@"base_location_id"];
    NSString *baseLocPathCol = [baseLocCols objectForKey:@"path"];

    NSString *artTokenTable = [tableMap objectForKey:@"artwork_token"];
    NSDictionary<NSString *, NSString *> *artTokenCols = artTokenTable.length ? MILoadColumnMapViaSelectZero(db, artTokenTable, NULL) : @{};

    NSString *bestArtTable = [tableMap objectForKey:@"best_artwork_token"];
    NSDictionary<NSString *, NSString *> *bestArtCols = bestArtTable.length ? MILoadColumnMapViaSelectZero(db, bestArtTable, NULL) : @{};

    NSString *artTable = [tableMap objectForKey:@"artwork"];
    NSDictionary<NSString *, NSString *> *artCols = artTable.length ? MILoadColumnMapViaSelectZero(db, artTable, NULL) : @{};
    NSString *artTableTokCol = [artCols objectForKey:@"artwork_token"];

    BOOL hasExtra = (extraTable.length && extraPKCol.length);
    BOOL hasState = (stateTable.length && statePKCol.length);
    BOOL hasStore = (storeTable.length && storePKCol.length);
    BOOL hasArtist = (artistTable.length && artistPKCol.length && artistNameCol.length && itemArtistCol.length);
    BOOL hasAlbArtist = (albArtistTable.length && albArtistPKCol.length && albArtistNameCol.length && itemAlbArtistCol.length);
    BOOL hasAlbum = (albumTable.length && albumPKCol.length && albumNameCol.length && itemAlbumCol.length);
    BOOL hasBaseLoc = (baseLocTable.length && baseLocPKCol.length && baseLocPathCol.length && itemBaseLocCol.length);
    BOOL hasRemoteLoc = (baseLocTable.length && baseLocPKCol.length && baseLocPathCol.length && itemRemoteLocCol.length);

    NSMutableString *sql = [NSMutableString string];
    [sql appendFormat:@"SELECT i.%@ AS pid, ", MIQuoteIdent(itemPKCol)];
    [sql appendString:(itemAlbumCol.length ? [NSString stringWithFormat:@"COALESCE(i.%@, 0) AS alb_pid, ", MIQuoteIdent(itemAlbumCol)] : @"0 AS alb_pid, ")];
    [sql appendString:(itemInLibCol.length ? [NSString stringWithFormat:@"COALESCE(i.%@, 0) AS in_lib, ", MIQuoteIdent(itemInLibCol)] : @"1 AS in_lib, ")];
    [sql appendString:(itemDateAddedCol.length ? [NSString stringWithFormat:@"CAST(COALESCE(i.%@, 0) AS REAL) AS date_added_val, ", MIQuoteIdent(itemDateAddedCol)] : @"0.0 AS date_added_val, ")];
    [sql appendString:(hasExtra && extraTitleCol.length ? [NSString stringWithFormat:@"COALESCE(e.%@, '') AS extra_title, ", MIQuoteIdent(extraTitleCol)] : @"'' AS extra_title, ")];
    [sql appendString:(hasExtra && extraLocCol.length ? [NSString stringWithFormat:@"COALESCE(e.%@, '') AS extra_loc, ", MIQuoteIdent(extraLocCol)] : @"'' AS extra_loc, ")];
    [sql appendString:(hasExtra && extraCacheCol.length ? [NSString stringWithFormat:@"COALESCE(e.%@, '') AS extra_cache, ", MIQuoteIdent(extraCacheCol)] : @"'' AS extra_cache, ")];
    [sql appendString:(hasState && stateTitleCol.length ? [NSString stringWithFormat:@"COALESCE(st.%@, '') AS state_title, ", MIQuoteIdent(stateTitleCol)] : @"'' AS state_title, ")];
    [sql appendString:(hasState && stateLocCol.length ? [NSString stringWithFormat:@"COALESCE(st.%@, '') AS state_loc, ", MIQuoteIdent(stateLocCol)] : @"'' AS state_loc, ")];
    [sql appendString:(hasArtist ? [NSString stringWithFormat:@"COALESCE(ar.%@, '') AS artist_name, ", MIQuoteIdent(artistNameCol)] : @"'' AS artist_name, ")];
    [sql appendString:(hasAlbArtist ? [NSString stringWithFormat:@"COALESCE(aa.%@, '') AS alb_artist_name, ", MIQuoteIdent(albArtistNameCol)] : @"'' AS alb_artist_name, ")];
    [sql appendString:(hasAlbum ? [NSString stringWithFormat:@"COALESCE(al.%@, '') AS album_name, ", MIQuoteIdent(albumNameCol)] : @"'' AS album_name, ")];
    [sql appendString:(hasBaseLoc ? [NSString stringWithFormat:@"COALESCE(bl.%@, '') AS base_path, ", MIQuoteIdent(baseLocPathCol)] : @"'' AS base_path, ")];
    [sql appendString:(hasRemoteLoc ? [NSString stringWithFormat:@"COALESCE(rl.%@, '') AS remote_path, ", MIQuoteIdent(baseLocPathCol)] : @"'' AS remote_path, ")];
    [sql appendString:(itemProtCol.length ? [NSString stringWithFormat:@"COALESCE(i.%@, 0) AS i_prot, ", MIQuoteIdent(itemProtCol)] : @"0 AS i_prot, ")];
    [sql appendString:(hasExtra && extraProtCol.length ? [NSString stringWithFormat:@"COALESCE(e.%@, 0) AS e_prot, ", MIQuoteIdent(extraProtCol)] : @"0 AS e_prot, ")];
    [sql appendString:(hasState && stateProtCol.length ? [NSString stringWithFormat:@"COALESCE(st.%@, 0) AS st_prot, ", MIQuoteIdent(stateProtCol)] : @"0 AS st_prot, ")];
    [sql appendString:(hasStore && storeProtCol.length ? [NSString stringWithFormat:@"COALESCE(sr.%@, 0) AS sr_prot, ", MIQuoteIdent(storeProtCol)] : @"0 AS sr_prot, ")];
    [sql appendString:(hasStore && storeSubCol.length ? [NSString stringWithFormat:@"COALESCE(sr.%@, 0) AS sr_sub ", MIQuoteIdent(storeSubCol)] : @"0 AS sr_sub ")];
    [sql appendFormat:@"FROM %@ i ", MIQuoteIdent(itemTable)];
    if (hasExtra) {
        [sql appendFormat:@"LEFT JOIN %@ e ON i.%@ = e.%@ ", MIQuoteIdent(extraTable), MIQuoteIdent(itemPKCol), MIQuoteIdent(extraPKCol)];
    }
    if (hasState) {
        [sql appendFormat:@"LEFT JOIN %@ st ON i.%@ = st.%@ ", MIQuoteIdent(stateTable), MIQuoteIdent(itemPKCol), MIQuoteIdent(statePKCol)];
    }
    if (hasStore) {
        [sql appendFormat:@"LEFT JOIN %@ sr ON i.%@ = sr.%@ ", MIQuoteIdent(storeTable), MIQuoteIdent(itemPKCol), MIQuoteIdent(storePKCol)];
    }
    if (hasArtist) {
        [sql appendFormat:@"LEFT JOIN %@ ar ON i.%@ = ar.%@ ", MIQuoteIdent(artistTable), MIQuoteIdent(itemArtistCol), MIQuoteIdent(artistPKCol)];
    }
    if (hasAlbArtist) {
        [sql appendFormat:@"LEFT JOIN %@ aa ON i.%@ = aa.%@ ", MIQuoteIdent(albArtistTable), MIQuoteIdent(itemAlbArtistCol), MIQuoteIdent(albArtistPKCol)];
    }
    if (hasAlbum) {
        [sql appendFormat:@"LEFT JOIN %@ al ON i.%@ = al.%@ ", MIQuoteIdent(albumTable), MIQuoteIdent(itemAlbumCol), MIQuoteIdent(albumPKCol)];
    }
    if (hasBaseLoc) {
        [sql appendFormat:@"LEFT JOIN %@ bl ON i.%@ = bl.%@ ", MIQuoteIdent(baseLocTable), MIQuoteIdent(itemBaseLocCol), MIQuoteIdent(baseLocPKCol)];
    }
    if (hasRemoteLoc) {
        [sql appendFormat:@"LEFT JOIN %@ rl ON i.%@ = rl.%@ ", MIQuoteIdent(baseLocTable), MIQuoteIdent(itemRemoteLocCol), MIQuoteIdent(baseLocPKCol)];
    }
    if (itemInLibCol.length) {
        [sql appendFormat:@"WHERE i.%@ = 1 ", MIQuoteIdent(itemInLibCol)];
    }
    if (itemDateAddedCol.length) {
        [sql appendFormat:@"ORDER BY COALESCE(i.%@, 0) DESC, i.%@ DESC;", MIQuoteIdent(itemDateAddedCol), MIQuoteIdent(itemPKCol)];
    } else {
        [sql appendFormat:@"ORDER BY i.%@ DESC;", MIQuoteIdent(itemPKCol)];
    }

    sqlite3_stmt *stmt = NULL;
    rc = sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL);
    if (rc != SQLITE_OK) {
        if (error) *error = MIDBError(rc, [NSString stringWithFormat:@"候補曲の検索に失敗しました: %s", sqlite3_errmsg(db)]);
        sqlite3_close(db);
        if (createdTempSubdir) [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
        return nil;
    }

    NSMutableArray<NSDictionary *> *candidates = [NSMutableArray array];
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        int64_t pid = sqlite3_column_int64(stmt, 0);
        int64_t albPID = sqlite3_column_int64(stmt, 1);
        int64_t inLib = sqlite3_column_int64(stmt, 2);
        double dateAddedRaw = sqlite3_column_double(stmt, 3);

        const unsigned char *cExTitle = sqlite3_column_text(stmt, 4);
        const unsigned char *cExLoc = sqlite3_column_text(stmt, 5);
        const unsigned char *cExCache = sqlite3_column_text(stmt, 6);
        const unsigned char *cStTitle = sqlite3_column_text(stmt, 7);
        const unsigned char *cStLoc = sqlite3_column_text(stmt, 8);
        const unsigned char *cArtist = sqlite3_column_text(stmt, 9);
        const unsigned char *cAlbArtist = sqlite3_column_text(stmt, 10);
        const unsigned char *cAlbum = sqlite3_column_text(stmt, 11);
        const unsigned char *cBasePath = sqlite3_column_text(stmt, 12);
        const unsigned char *cRemotePath = sqlite3_column_text(stmt, 13);

        int64_t iProt = sqlite3_column_int64(stmt, 14);
        int64_t eProt = sqlite3_column_int64(stmt, 15);
        int64_t stProt = sqlite3_column_int64(stmt, 16);
        int64_t srProt = sqlite3_column_int64(stmt, 17);
        int64_t srSub = sqlite3_column_int64(stmt, 18);

        if (inLib != 1) continue;
        if (iProt != 0 || eProt != 0 || stProt != 0 || srProt != 0 || srSub != 0) continue;

        NSString *exLoc = cExLoc ? [NSString stringWithUTF8String:(const char *)cExLoc] : @"";
        NSString *stLoc = cStLoc ? [NSString stringWithUTF8String:(const char *)cStLoc] : @"";
        NSString *loc = exLoc.length ? exLoc : stLoc;
        if (!MIIsMusicImporterLocationFilename(loc)) continue;

        NSString *exTitle = cExTitle ? [NSString stringWithUTF8String:(const char *)cExTitle] : @"";
        NSString *stTitle = cStTitle ? [NSString stringWithUTF8String:(const char *)cStTitle] : @"";
        NSString *title = exTitle.length ? exTitle : (stTitle.length ? stTitle : [[loc lastPathComponent] stringByDeletingPathExtension]);

        NSString *artist = cArtist ? [NSString stringWithUTF8String:(const char *)cArtist] : @"";
        if (!artist.length && cAlbArtist) {
            artist = [NSString stringWithUTF8String:(const char *)cAlbArtist];
        }
        if (!artist.length) artist = @"不明なアーティスト";

        NSString *album = cAlbum ? [NSString stringWithUTF8String:(const char *)cAlbum] : @"";
        NSString *basePath = cBasePath ? [NSString stringWithUTF8String:(const char *)cBasePath] : @"";
        NSString *remotePath = cRemotePath ? [NSString stringWithUTF8String:(const char *)cRemotePath] : @"";
        NSString *legacyCacheID = cExCache ? [NSString stringWithUTF8String:(const char *)cExCache] : @"";

        BOOL hasArtwork = NO;
        BOOL hasArtworkFileRow = NO;
        BOOL hasAlbumArtwork = NO;
        MIInspectArtworkStatusForTrack(db, artTokenTable, artTokenCols,
                                       bestArtTable, bestArtCols,
                                       artTable, artTableTokCol,
                                       pid, albPID, legacyCacheID,
                                       &hasArtwork, &hasArtworkFileRow, &hasAlbumArtwork);

        NSString *resolvedPath = MIResolveCandidateFilePathReadOnly(resolvedMediaRoot, controlDir,
                                                                     basePath, remotePath, loc);
        int64_t importedEpoch = MIUnixEpochFromML3Timestamp(dateAddedRaw);

        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        [d setObject:[NSNumber numberWithLongLong:pid] forKey:@"itemPID"];
        [d setObject:(title.length ? title : @"無題") forKey:@"title"];
        [d setObject:artist forKey:@"artist"];
        [d setObject:album forKey:@"album"];
        [d setObject:loc forKey:@"storedLocation"];
        if (resolvedPath.length) {
            [d setObject:resolvedPath forKey:@"filePath"];
        }
        [d setObject:[NSNumber numberWithBool:hasArtwork] forKey:@"hasArtwork"];
        [d setObject:[NSNumber numberWithBool:hasArtworkFileRow] forKey:@"hasArtworkFileRow"];
        [d setObject:[NSNumber numberWithBool:(artTable.length > 0)] forKey:@"artworkTablePresent"];
        [d setObject:[NSNumber numberWithBool:hasAlbumArtwork] forKey:@"hasAlbumArtwork"];
        [d setObject:[NSNumber numberWithLongLong:importedEpoch] forKey:@"importedAtEpoch"];
        [candidates addObject:[d copy]];
    }
    sqlite3_finalize(stmt);

    sqlite3_close(db);
    if (createdTempSubdir) {
        [[NSFileManager defaultManager] removeItemAtPath:createdTempSubdir error:NULL];
    }
    return [candidates copy];
}

@end
