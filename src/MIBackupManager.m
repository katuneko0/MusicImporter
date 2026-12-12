/*
 * MusicImporter - Backup, restore, and safe audio copy manager (Foundation only)
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import "MIBackupManager.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <dirent.h>

static NSString *const kMIBackupErrorDomain = @"com.katuneko.musicimporter.backup";
static NSString *const kMIExpectedBundleID = @"com.katuneko.musicimporter";

static NSError *MIMakeError(NSInteger code, NSString *msg) {
    return [NSError errorWithDomain:kMIBackupErrorDomain
                               code:code
                           userInfo:@{ NSLocalizedDescriptionKey: msg ?: @"Unknown error" }];
}

static uint32_t MIRandomUniform(uint32_t upperBound) {
#ifdef __APPLE__
    return arc4random_uniform(upperBound);
#else
    if (upperBound == 0) return 0;
    uint32_t r = 0;
    int fd = open("/dev/urandom", O_RDONLY);
    if (fd >= 0) {
        ssize_t n = read(fd, &r, sizeof(r));
        close(fd);
        if (n == (ssize_t)sizeof(r)) {
            return r % upperBound;
        }
    }
    return (uint32_t)(rand() % (int)upperBound);
#endif
}

static BOOL MICopyFilePosixStrict(NSString *srcPath, NSString *dstPath, BOOL failIfExists,
                                  unsigned long long *outSize, NSError **error) {
    const char *src = srcPath.fileSystemRepresentation;
    const char *dst = dstPath.fileSystemRepresentation;
    if (!src || !dst) {
        if (error) *error = MIMakeError(1, @"無効なファイルパスです");
        return NO;
    }

    struct stat srcSt;
    if (lstat(src, &srcSt) != 0) {
        if (error) *error = MIMakeError(errno, [NSString stringWithFormat:@"コピー元が見つかりません (%s): %s", src, strerror(errno)]);
        return NO;
    }
    if (!S_ISREG(srcSt.st_mode)) {
        if (error) *error = MIMakeError(EINVAL, [NSString stringWithFormat:@"コピー元が通常ファイルではありません: %@", srcPath]);
        return NO;
    }

    int inFd = open(src, O_RDONLY);
    if (inFd < 0) {
        if (error) *error = MIMakeError(errno, [NSString stringWithFormat:@"コピー元を開けません (%@): %s", srcPath, strerror(errno)]);
        return NO;
    }

    int flags = O_WRONLY | O_CREAT | (failIfExists ? O_EXCL : O_TRUNC);
    int outFd = open(dst, flags, 0644);
    if (outFd < 0) {
        int e = errno;
        close(inFd);
        if (error) *error = MIMakeError(e, [NSString stringWithFormat:@"コピー先を作成できません (%@): %s", dstPath, strerror(e)]);
        return NO;
    }

    uint8_t buf[65536];
    BOOL ok = YES;
    int copyErr = 0;
    unsigned long long totalWritten = 0;
    for (;;) {
        ssize_t nRead = read(inFd, buf, sizeof(buf));
        if (nRead < 0) {
            if (errno == EINTR) continue;
            ok = NO;
            copyErr = errno;
            break;
        }
        if (nRead == 0) break;

        ssize_t off = 0;
        while (off < nRead) {
            ssize_t nWrote = write(outFd, buf + off, (size_t)(nRead - off));
            if (nWrote < 0) {
                if (errno == EINTR) continue;
                ok = NO;
                copyErr = errno;
                break;
            }
            off += nWrote;
            totalWritten += (unsigned long long)nWrote;
        }
        if (!ok) break;
    }

    if (ok && fsync(outFd) != 0) {
        ok = NO;
        copyErr = errno;
    }
    close(inFd);
    if (close(outFd) != 0 && ok) {
        ok = NO;
        copyErr = errno;
    }

    if (!ok) {
        unlink(dst);
        if (error) *error = MIMakeError(copyErr, [NSString stringWithFormat:@"ファイルコピー失敗 (%@ -> %@): %s", srcPath, dstPath, strerror(copyErr)]);
        return NO;
    }

    struct stat dstSt;
    if (stat(dst, &dstSt) != 0) {
        int e = errno;
        unlink(dst);
        if (error) *error = MIMakeError(e, [NSString stringWithFormat:@"コピー後のサイズ検証失敗 (%@): %s", dstPath, strerror(e)]);
        return NO;
    }
    if ((unsigned long long)dstSt.st_size != (unsigned long long)srcSt.st_size || totalWritten != (unsigned long long)srcSt.st_size) {
        unlink(dst);
        if (error) *error = MIMakeError(EIO, [NSString stringWithFormat:@"ファイルサイズ不一致: src=%llu dst=%llu written=%llu",
                                              (unsigned long long)srcSt.st_size,
                                              (unsigned long long)dstSt.st_size,
                                              totalWritten]);
        return NO;
    }

    if (outSize) *outSize = (unsigned long long)dstSt.st_size;
    return YES;
}

static void MIFsyncDirectoryBestEffort(NSString *dirPath) {
    const char *p = dirPath.fileSystemRepresentation;
    if (!p) return;
    int fd = open(p, O_RDONLY);
    if (fd >= 0) {
        fsync(fd);
        close(fd);
    }
}

@implementation MIBackupFileEntry
@synthesize filename = _filename;
@synthesize originalPath = _originalPath;
@synthesize size = _size;
@end

@implementation MIBackupInfo
@synthesize directoryPath = _directoryPath;
@synthesize manifestPath = _manifestPath;
@synthesize timestamp = _timestamp;
@synthesize appIdentifier = _appIdentifier;
@synthesize appVersion = _appVersion;
@synthesize createdAt = _createdAt;
@synthesize files = _files;
@end

@implementation MIBackupManager

+ (nullable MIBackupInfo *)backupDatabaseAtPath:(NSString *)dbPath
                                    backupsRoot:(NSString *)backupsRoot
                                     appVersion:(NSString *)appVersion
                                   keepMaxCount:(NSUInteger)keepMaxCount
                                         logger:(MILogger *)logger
                                          error:(NSError **)error {
    if (!dbPath.length || !backupsRoot.length) {
        if (error) *error = MIMakeError(EINVAL, @"バックアップ対象のDBパスまたは保存先が空です");
        return nil;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    struct stat dbSt;
    if (lstat(dbPath.fileSystemRepresentation, &dbSt) != 0) {
        if (error) *error = MIMakeError(errno, [NSString stringWithFormat:@"DBが存在しません (%@): %s", dbPath, strerror(errno)]);
        return nil;
    }

    if (![fm createDirectoryAtPath:backupsRoot withIntermediateDirectories:YES attributes:nil error:error]) {
        return nil;
    }

    NSString *baseTs = MIFormatTimestampForFilename();
    NSString *ts = baseTs;
    NSString *backupDir = nil;
    for (int i = 0; i < 100; i++) {
        NSString *candidateTs = (i == 0) ? baseTs : [NSString stringWithFormat:@"%@-%d", baseTs, i];
        NSString *candidateDir = [backupsRoot stringByAppendingPathComponent:candidateTs];
        if (![fm fileExistsAtPath:candidateDir]) {
            ts = candidateTs;
            backupDir = candidateDir;
            break;
        }
    }
    if (!backupDir) {
        if (error) *error = MIMakeError(EEXIST, @"一意なバックアップディレクトリを作成できませんでした");
        return nil;
    }

    if (![fm createDirectoryAtPath:backupDir withIntermediateDirectories:YES attributes:nil error:error]) {
        return nil;
    }

    NSMutableArray<NSString *> *sourcePaths = [NSMutableArray arrayWithObject:dbPath];
    for (NSString *suffix in @[ @"-wal", @"-shm" ]) {
        NSString *sidecar = [dbPath stringByAppendingString:suffix];
        struct stat st;
        if (lstat(sidecar.fileSystemRepresentation, &st) == 0 && S_ISREG(st.st_mode)) {
            [sourcePaths addObject:sidecar];
        }
    }

    NSMutableArray<MIBackupFileEntry *> *entries = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *manifestFiles = [NSMutableArray array];

    for (NSString *srcPath in sourcePaths) {
        NSString *filename = [srcPath lastPathComponent];
        NSString *dstPath = [backupDir stringByAppendingPathComponent:filename];
        unsigned long long sz = 0;
        NSError *copyErr = nil;
        if (!MICopyFilePosixStrict(srcPath, dstPath, YES, &sz, &copyErr)) {
            [fm removeItemAtPath:backupDir error:NULL];
            if (error) *error = copyErr;
            return nil;
        }

        MIBackupFileEntry *entry = [[MIBackupFileEntry alloc] init];
        entry.filename = filename;
        entry.originalPath = srcPath;
        entry.size = sz;
        [entries addObject:entry];

        [manifestFiles addObject:@{
            @"filename": filename,
            @"originalPath": srcPath,
            @"size": @(sz)
        }];
        [logger log:@"[Backup] コピー完了: %@ (%llu bytes)", filename, sz];
    }

    NSDate *now = [NSDate date];
    NSString *ver = appVersion.length ? appVersion : @"1.0.0";
    NSDictionary *manifestDict = @{
        @"appIdentifier": kMIExpectedBundleID,
        @"appVersion": ver,
        @"createdAt": now,
        @"timestamp": ts,
        @"databasePath": dbPath,
        @"files": manifestFiles
    };

    NSError *plistErr = nil;
    NSData *plistData = [NSPropertyListSerialization dataWithPropertyList:manifestDict
                                                                    format:NSPropertyListXMLFormat_v1_0
                                                                   options:0
                                                                     error:&plistErr];
    if (!plistData) {
        [fm removeItemAtPath:backupDir error:NULL];
        if (error) *error = plistErr ?: MIMakeError(EIO, @"manifest.plistの生成に失敗しました");
        return nil;
    }

    NSString *manifestPath = [backupDir stringByAppendingPathComponent:@"manifest.plist"];
    int mfd = open(manifestPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL, 0644);
    if (mfd < 0) {
        int e = errno;
        [fm removeItemAtPath:backupDir error:NULL];
        if (error) *error = MIMakeError(e, [NSString stringWithFormat:@"manifest.plist書き込み不可: %s", strerror(e)]);
        return nil;
    }
    const uint8_t *mbytes = (const uint8_t *)plistData.bytes;
    NSUInteger mlen = plistData.length;
    NSUInteger moff = 0;
    BOOL mOk = YES;
    int mErr = 0;
    while (moff < mlen) {
        ssize_t w = write(mfd, mbytes + moff, mlen - moff);
        if (w < 0) {
            if (errno == EINTR) continue;
            mOk = NO;
            mErr = errno;
            break;
        }
        moff += (NSUInteger)w;
    }
    if (mOk && fsync(mfd) != 0) {
        mOk = NO;
        mErr = errno;
    }
    close(mfd);
    if (!mOk) {
        [fm removeItemAtPath:backupDir error:NULL];
        if (error) *error = MIMakeError(mErr, [NSString stringWithFormat:@"manifest.plist保存失敗: %s", strerror(mErr)]);
        return nil;
    }
    MIFsyncDirectoryBestEffort(backupDir);

    [logger log:@"[Backup] manifest.plist 保存完了: %@", manifestPath];

    if (keepMaxCount > 0) {
        [self pruneBackupsInRoot:backupsRoot keepMaxCount:keepMaxCount logger:logger];
    }

    MIBackupInfo *info = [[MIBackupInfo alloc] init];
    info.directoryPath = backupDir;
    info.manifestPath = manifestPath;
    info.timestamp = ts;
    info.appIdentifier = kMIExpectedBundleID;
    info.appVersion = ver;
    info.createdAt = now;
    info.files = entries;
    return info;
}

+ (nullable MIBackupInfo *)parseBackupDirectory:(NSString *)dirPath error:(NSError **)error {
    NSString *manifestPath = [dirPath stringByAppendingPathComponent:@"manifest.plist"];
    NSData *data = [NSData dataWithContentsOfFile:manifestPath options:0 error:error];
    if (!data.length) return nil;

    NSPropertyListFormat fmt = NSPropertyListXMLFormat_v1_0;
    id obj = [NSPropertyListSerialization propertyListWithData:data
                                                       options:NSPropertyListImmutable
                                                        format:&fmt
                                                         error:error];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        if (error) *error = MIMakeError(EINVAL, @"manifest.plist形式が不正です");
        return nil;
    }
    NSDictionary *dict = (NSDictionary *)obj;
    NSString *appID = [dict objectForKey:@"appIdentifier"];
    if (![appID isKindOfClass:[NSString class]] || ![appID isEqualToString:kMIExpectedBundleID]) {
        if (error) *error = MIMakeError(EACCES, @"このアプリのバックアップではないため拒否しました");
        return nil;
    }

    NSArray *rawFiles = [dict objectForKey:@"files"];
    if (![rawFiles isKindOfClass:[NSArray class]] || rawFiles.count == 0) {
        if (error) *error = MIMakeError(EINVAL, @"バックアップファイル一覧が空です");
        return nil;
    }

    NSMutableArray<MIBackupFileEntry *> *entries = [NSMutableArray array];
    for (id item in rawFiles) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSString *fname = [item objectForKey:@"filename"];
        NSString *orig = [item objectForKey:@"originalPath"];
        NSNumber *szNum = [item objectForKey:@"size"];
        if (![fname isKindOfClass:[NSString class]] || ![orig isKindOfClass:[NSString class]] || ![szNum isKindOfClass:[NSNumber class]]) {
            continue;
        }
        NSString *backedPath = [dirPath stringByAppendingPathComponent:fname];
        struct stat st;
        if (lstat(backedPath.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) {
            if (error) *error = MIMakeError(ENOENT, [NSString stringWithFormat:@"バックアップ実体が欠損しています: %@", backedPath]);
            return nil;
        }
        if ((unsigned long long)st.st_size != [szNum unsignedLongLongValue]) {
            if (error) *error = MIMakeError(EIO, [NSString stringWithFormat:@"バックアップサイズ不一致: %@ (expected=%llu actual=%llu)",
                                                  fname, [szNum unsignedLongLongValue], (unsigned long long)st.st_size]);
            return nil;
        }
        MIBackupFileEntry *e = [[MIBackupFileEntry alloc] init];
        e.filename = fname;
        e.originalPath = orig;
        e.size = [szNum unsignedLongLongValue];
        [entries addObject:e];
    }

    if (entries.count == 0) {
        if (error) *error = MIMakeError(EINVAL, @"有効なバックアップエントリがありません");
        return nil;
    }

    MIBackupInfo *info = [[MIBackupInfo alloc] init];
    info.directoryPath = dirPath;
    info.manifestPath = manifestPath;
    info.timestamp = [[dict objectForKey:@"timestamp"] isKindOfClass:[NSString class]] ? [dict objectForKey:@"timestamp"] : [dirPath lastPathComponent];
    info.appIdentifier = appID;
    info.appVersion = [[dict objectForKey:@"appVersion"] isKindOfClass:[NSString class]] ? [dict objectForKey:@"appVersion"] : @"";
    info.createdAt = [[dict objectForKey:@"createdAt"] isKindOfClass:[NSDate class]] ? [dict objectForKey:@"createdAt"] : nil;
    info.files = entries;
    return info;
}

+ (NSArray<NSString *> *)sortedBackupDirNamesInRoot:(NSString *)backupsRoot {
    NSArray<NSString *> *items = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:backupsRoot error:NULL];
    if (!items.count) return @[];
    NSMutableArray<NSString *> *dirs = [NSMutableArray array];
    for (NSString *name in items) {
        if ([name hasPrefix:@"."]) continue;
        NSString *full = [backupsRoot stringByAppendingPathComponent:name];
        struct stat st;
        if (lstat(full.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode)) {
            NSString *manifest = [full stringByAppendingPathComponent:@"manifest.plist"];
            if (access(manifest.fileSystemRepresentation, F_OK) == 0) {
                [dirs addObject:name];
            }
        }
    }
    [dirs sortUsingSelector:@selector(compare:)];
    return dirs;
}

+ (void)pruneBackupsInRoot:(NSString *)backupsRoot keepMaxCount:(NSUInteger)keepMaxCount logger:(MILogger *)logger {
    NSArray<NSString *> *sorted = [self sortedBackupDirNamesInRoot:backupsRoot];
    if (sorted.count <= keepMaxCount) return;
    NSUInteger removeCount = sorted.count - keepMaxCount;
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSUInteger i = 0; i < removeCount; i++) {
        NSString *oldDir = [backupsRoot stringByAppendingPathComponent:[sorted objectAtIndex:i]];
        NSError *rmErr = nil;
        if ([fm removeItemAtPath:oldDir error:&rmErr]) {
            [logger log:@"[Backup] 古いバックアップを削除 (上限%lu保持): %@", (unsigned long)keepMaxCount, [sorted objectAtIndex:i]];
        } else {
            [logger log:@"[Backup] 古いバックアップ削除スキップ (%@): %@", [sorted objectAtIndex:i], rmErr.localizedDescription];
        }
    }
}

+ (nullable MIBackupInfo *)latestBackupInRoot:(NSString *)backupsRoot
                                       logger:(MILogger *)logger
                                        error:(NSError **)error {
    NSArray<NSString *> *sorted = [self sortedBackupDirNamesInRoot:backupsRoot];
    if (!sorted.count) {
        if (error) *error = MIMakeError(ENOENT, @"利用可能なバックアップが見つかりません");
        return nil;
    }

    NSError *lastErr = nil;
    for (NSInteger i = (NSInteger)sorted.count - 1; i >= 0; i--) {
        NSString *dir = [backupsRoot stringByAppendingPathComponent:[sorted objectAtIndex:(NSUInteger)i]];
        NSError *parseErr = nil;
        MIBackupInfo *info = [self parseBackupDirectory:dir error:&parseErr];
        if (info) return info;
        lastErr = parseErr;
        [logger log:@"[Backup] 検証失敗スキップ (%@): %@", [sorted objectAtIndex:(NSUInteger)i], parseErr.localizedDescription];
    }

    if (error) *error = lastErr ?: MIMakeError(ENOENT, @"有効なバックアップが見つかりませんでした");
    return nil;
}

+ (BOOL)restoreBackup:(MIBackupInfo *)backup
           grantBlock:(MIMediaGrantBlock)grantBlock
               logger:(MILogger *)logger
                error:(NSError **)error {
    if (!backup || ![backup.appIdentifier isEqualToString:kMIExpectedBundleID]) {
        if (error) *error = MIMakeError(EACCES, @"このアプリが作成したバックアップ以外は復元できません");
        return NO;
    }

    // Re-validate backup integrity before touching originals
    NSError *valErr = nil;
    MIBackupInfo *verified = [self parseBackupDirectory:backup.directoryPath error:&valErr];
    if (!verified) {
        if (error) *error = valErr ?: MIMakeError(EINVAL, @"バックアップ検証に失敗しました");
        return NO;
    }

    if (grantBlock) {
        NSError *grantErr = nil;
        if (!grantBlock(@"/private/var/mobile/Media", &grantErr)) {
            if (error) *error = grantErr ?: MIMakeError(EPERM, @"Media領域への権限取得に失敗しました");
            return NO;
        }
    }

    for (MIBackupFileEntry *entry in verified.files) {
        NSString *srcPath = [verified.directoryPath stringByAppendingPathComponent:entry.filename];
        NSString *dstPath = entry.originalPath;
        NSString *dstDir = [dstPath stringByDeletingLastPathComponent];

        if (grantBlock) {
            NSError *subGrantErr = nil;
            if (access(dstDir.fileSystemRepresentation, W_OK) != 0) {
                grantBlock(dstDir, &subGrantErr);
            }
            if (access(dstPath.fileSystemRepresentation, F_OK) == 0 && access(dstPath.fileSystemRepresentation, W_OK) != 0) {
                grantBlock(dstPath, &subGrantErr);
            }
        }

        // Write to temp file in destination dir then atomically rename over target
        NSString *tmpPath = [dstDir stringByAppendingPathComponent:
                             [NSString stringWithFormat:@".%@.restore_%u.tmp", entry.filename, MIRandomUniform(1000000)]];
        unsigned long long copiedSize = 0;
        NSError *copyErr = nil;
        if (!MICopyFilePosixStrict(srcPath, tmpPath, NO, &copiedSize, &copyErr)) {
            if (error) *error = copyErr;
            return NO;
        }

        if (rename(tmpPath.fileSystemRepresentation, dstPath.fileSystemRepresentation) != 0) {
            int e = errno;
            unlink(tmpPath.fileSystemRepresentation);
            if (error) *error = MIMakeError(e, [NSString stringWithFormat:@"復元ファイル置換に失敗 (%@): %s", dstPath, strerror(e)]);
            return NO;
        }
        MIFsyncDirectoryBestEffort(dstDir);
        [logger log:@"[Restore] 復元完了: %@ (%llu bytes)", dstPath, copiedSize];
    }

    // Warn if live -wal exists on disk when backup did not contain -wal (never delete library files)
    BOOL backupHasWal = NO;
    NSString *mainDBPath = nil;
    for (MIBackupFileEntry *entry in verified.files) {
        if ([entry.filename hasSuffix:@".sqlitedb"]) {
            mainDBPath = entry.originalPath;
        } else if ([entry.filename hasSuffix:@"-wal"]) {
            backupHasWal = YES;
        }
    }
    if (mainDBPath && !backupHasWal) {
        NSString *liveWal = [mainDBPath stringByAppendingString:@"-wal"];
        struct stat wst;
        if (lstat(liveWal.fileSystemRepresentation, &wst) == 0 && wst.st_size > 0) {
            [logger log:@"[Restore][警告] バックアップに -wal は含まれていませんが、現在の端末上に -wal (%lld bytes) が存在します。削除は行っていません。再起動後も反映されない場合は確認してください。", (long long)wst.st_size];
        }
    }

    return YES;
}

+ (BOOL)isValidFxxFolderName:(NSString *)name {
    if (name.length != 3) return NO;
    unichar c0 = [name characterAtIndex:0];
    unichar c1 = [name characterAtIndex:1];
    unichar c2 = [name characterAtIndex:2];
    return (c0 == 'F' && c1 >= '0' && c1 <= '9' && c2 >= '0' && c2 <= '9');
}

+ (BOOL)copyMP3SafelyFromPath:(NSString *)sourcePath
           intoDestinationDir:(NSString *)destDir
              createIfMissing:(BOOL)createIfMissing
                   grantBlock:(MIMediaGrantBlock)grantBlock
                  outFilename:(NSString **)outFilename
                  outFullPath:(NSString **)outFullPath
                       logger:(MILogger *)logger
                        error:(NSError **)error {
    if (!sourcePath.length || !destDir.length) {
        if (error) *error = MIMakeError(EINVAL, @"コピー元またはコピー先ディレクトリが空です");
        return NO;
    }

    struct stat dirSt;
    if (lstat(destDir.fileSystemRepresentation, &dirSt) != 0) {
        if (!createIfMissing) {
            int e = errno;
            if (error) *error = MIMakeError(e, [NSString stringWithFormat:@"コピー先ディレクトリが存在しません (%@): %s", destDir, strerror(e)]);
            return NO;
        }
        NSString *parentDir = [destDir stringByDeletingLastPathComponent];
        if (grantBlock && parentDir.length && access(parentDir.fileSystemRepresentation, W_OK) != 0) {
            grantBlock(parentDir, NULL);
        }
        NSError *mkErr = nil;
        if (![[NSFileManager defaultManager] createDirectoryAtPath:destDir
                                       withIntermediateDirectories:YES
                                                        attributes:nil
                                                             error:&mkErr]) {
            if (error) {
                *error = mkErr ?: MIMakeError(EIO, [NSString stringWithFormat:@"コピー先ディレクトリ作成失敗 (%@)", destDir]);
            }
            return NO;
        }
        [logger log:@"[Copy] コピー先ディレクトリ作成: %@", destDir];
    }

    if (grantBlock && access(destDir.fileSystemRepresentation, W_OK) != 0) {
        grantBlock(destDir, NULL);
    }

    static const char kAlpha[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZ";
    NSString *rawExt = sourcePath.pathExtension.lowercaseString;
    BOOL validExt = (rawExt.length >= 1 && rawExt.length <= 8);
    if (validExt) {
        for (NSUInteger i = 0; i < rawExt.length; i++) {
            unichar ch = [rawExt characterAtIndex:i];
            BOOL okChar = ((ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9'));
            if (!okChar) {
                validExt = NO;
                break;
            }
        }
    }
    NSString *destExt = validExt ? rawExt : @"mp3";

    NSString *destFilename = nil;
    NSString *destPath = nil;
    unsigned long long copiedSize = 0;
    NSError *lastErr = nil;

    for (int attempt = 0; attempt < 64; attempt++) {
        char rnd[9];
        for (int i = 0; i < 8; i++) {
            rnd[i] = kAlpha[MIRandomUniform(26)];
        }
        rnd[8] = '\0';
        NSString *candidateName = [NSString stringWithFormat:@"%s.%@", rnd, destExt];
        NSString *candidatePath = [destDir stringByAppendingPathComponent:candidateName];

        struct stat existSt;
        if (lstat(candidatePath.fileSystemRepresentation, &existSt) == 0) {
            continue; // Never overwrite existing file
        }

        NSError *copyErr = nil;
        if (MICopyFilePosixStrict(sourcePath, candidatePath, YES, &copiedSize, &copyErr)) {
            destFilename = candidateName;
            destPath = candidatePath;
            MIFsyncDirectoryBestEffort(destDir);
            break;
        }
        if (copyErr.code == EEXIST) {
            continue;
        }
        lastErr = copyErr;
        break;
    }

    if (!destPath) {
        if (error) *error = lastErr ?: MIMakeError(EEXIST, @"8文字ランダムファイル名の確保に失敗しました");
        return NO;
    }

    [logger log:@"[Copy] 音声ファイルコピー＆サイズ検証成功 (.%@): %@ (%llu bytes)", destExt, destPath, copiedSize];
    if (outFilename) *outFilename = destFilename;
    if (outFullPath) *outFullPath = destPath;
    return YES;
}

+ (BOOL)copyMP3SafelyFromPath:(NSString *)sourcePath
                 intoMusicDir:(NSString *)musicDir
                   grantBlock:(MIMediaGrantBlock)grantBlock
            outRelativeFolder:(NSString **)outFolder
                  outFilename:(NSString **)outFilename
                  outFullPath:(NSString **)outFullPath
                       logger:(MILogger *)logger
                        error:(NSError **)error {
    if (!sourcePath.length || !musicDir.length) {
        if (error) *error = MIMakeError(EINVAL, @"コピー元またはコピー先Musicディレクトリが空です");
        return NO;
    }

    struct stat musicSt;
    if (lstat(musicDir.fileSystemRepresentation, &musicSt) != 0) {
        if (mkdir(musicDir.fileSystemRepresentation, 0755) != 0) {
            int e = errno;
            if (error) *error = MIMakeError(e, [NSString stringWithFormat:@"Musicディレクトリが存在せず作成も不可 (%@): %s", musicDir, strerror(e)]);
            return NO;
        }
        [logger log:@"[Copy] Musicディレクトリ作成: %@", musicDir];
    }

    if (grantBlock && access(musicDir.fileSystemRepresentation, W_OK) != 0) {
        grantBlock(musicDir, NULL);
    }

    NSMutableArray<NSString *> *fxxFolders = [NSMutableArray array];
    DIR *d = opendir(musicDir.fileSystemRepresentation);
    if (d) {
        struct dirent *ent;
        while ((ent = readdir(d)) != NULL) {
            if (!strcmp(ent->d_name, ".") || !strcmp(ent->d_name, "..")) continue;
            NSString *name = [NSString stringWithUTF8String:ent->d_name];
            if ([self isValidFxxFolderName:name]) {
                NSString *candidate = [musicDir stringByAppendingPathComponent:name];
                struct stat st;
                if (lstat(candidate.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode)) {
                    [fxxFolders addObject:name];
                }
            }
        }
        closedir(d);
    }
    [fxxFolders sortUsingSelector:@selector(compare:)];

    NSString *chosenFolder = fxxFolders.firstObject;
    if (!chosenFolder) {
        chosenFolder = @"F00";
        NSString *f00Path = [musicDir stringByAppendingPathComponent:chosenFolder];
        if (mkdir(f00Path.fileSystemRepresentation, 0755) != 0 && errno != EEXIST) {
            int e = errno;
            if (error) *error = MIMakeError(e, [NSString stringWithFormat:@"F00フォルダ作成失敗 (%@): %s", f00Path, strerror(e)]);
            return NO;
        }
        [logger log:@"[Copy] 既存Fxxなしのため新規作成: %@", f00Path];
    } else {
        [logger log:@"[Copy] 既存フォルダ再利用: %@ (候補数=%lu)", chosenFolder, (unsigned long)fxxFolders.count];
    }

    NSString *targetDir = [musicDir stringByAppendingPathComponent:chosenFolder];
    if (![self copyMP3SafelyFromPath:sourcePath
                  intoDestinationDir:targetDir
                     createIfMissing:NO
                          grantBlock:grantBlock
                         outFilename:outFilename
                         outFullPath:outFullPath
                              logger:logger
                               error:error]) {
        return NO;
    }
    if (outFolder) *outFolder = chosenFolder;
    return YES;
}

+ (BOOL)removeFailedImportMP3AtPath:(NSString *)mp3Path logger:(MILogger *)logger {
    if (!mp3Path.length) return NO;
    if (unlink(mp3Path.fileSystemRepresentation) == 0) {
        [logger log:@"[Rollback] 失敗に伴いコピー済み音声ファイルを削除しました: %@", mp3Path];
        return YES;
    }
    [logger log:@"[Rollback] コピー済み音声ファイル削除に失敗 (%@): %s", mp3Path, strerror(errno)];
    return NO;
}

@end
