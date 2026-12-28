// TLBundlePatch.m
//
// 对应上游 https://github.com/981773252/tesla-root-ios-live-camera-ipa 的
// tools/patch_ios_bundle.py，目标固定为 Tesla iOS 4.63.5 (4961)：
//   main.jsbundle 130,755,079 B, Hermes v96
//   原版 md5 e57981d142202c119183483525663411
//   v5   md5 4306efc42e047554a87ccfbd95469e93
//
// 改动：
//   - 4 个门控函数整体替换为 LoadConstTrue r0; Ret r0 (78 00 5c 00)
//   - 5 处横幅行 JmpFalse -> Jmp + Unreachable
//   - 重算末尾 20 字节 SHA1
//
// 只有原版 md5 完全匹配才动手；改完在临时文件上核对 v5 md5 后再原子 rename。
// 沙箱内的 App 进程通常没有写 App 包目录的权限，因此 deb 的 postinst 会用 root
// 调 TLLPatcher --patch-all 完成实际写入；tweak 运行时也会尝试一次（某些越狱环境可行）。

#import "TLBundlePatch.h"
#include <CommonCrypto/CommonDigest.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <errno.h>
#include <string.h>
#include <stdlib.h>
#include <stdarg.h>

static NSString *const kTag = @"[TeslaLiveCam]";

void TLLog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSLog(@"%@ %@", kTag, msg);
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"teslalivecam.log"];
    FILE *f = fopen(path.fileSystemRepresentation, "a");
    if (f != NULL) {
        fprintf(f, "%s\n", msg.UTF8String);
        fclose(f);
    }
}

#pragma mark - Constants

static const off_t kBundleSize = 130755079LL;
static const char *kOriginalMD5 = "e57981d142202c119183483525663411";
static const char *kPatchedMD5  = "4306efc42e047554a87ccfbd95469e93";
static NSString *const kBackupSuffix = @".teslalivecam.orig";
static NSString *const kTempSuffix   = @".teslalivecam.tmp";

typedef struct {
    uint32_t off;
    uint32_t len;
} TLFuncPatch;

static const TLFuncPatch kFuncPatches[] = {
    { 0x03B88A38, 101 }, // capableShowingWebcam
    { 0x03D78936,  77 }, // shouldShowVehicleCameraRow
    { 0x0322073D,  34 }, // isWebcamAvailable
    { 0x041DA581, 170 }, // canShowWebcam (VehicleCamerasScreen)
};

static const uint8_t kTrueRet[4] = { 0x78, 0x00, 0x5c, 0x00 };

typedef struct {
    uint32_t off;
    uint8_t oldb[3];
    uint8_t newb[3];
} TLJmpPatch;

static const TLJmpPatch kJmpPatches[] = {
    { 0x03D2D581, { 0x92, 0x71, 0x40 }, { 0x8E, 0x71, 0x00 } }, // VehicleChargingBalanceRow
    { 0x03D2DCB2, { 0x92, 0x3C, 0x18 }, { 0x8E, 0x3C, 0x00 } }, // DismissableSecureYourAccountPromptRow
    { 0x03D2DCF4, { 0x92, 0x24, 0x16 }, { 0x8E, 0x24, 0x00 } }, // FinancingOverduePayment
    { 0x03D2DD1E, { 0x92, 0x29, 0x15 }, { 0x8E, 0x29, 0x00 } }, // FinancingLeaseReturnBanner
    { 0x03D2DD4D, { 0x92, 0x24, 0x11 }, { 0x8E, 0x24, 0x00 } }, // FinancingIDVerificationBanner
};

#define TLL_ARRAY_LEN(a) (sizeof(a) / sizeof((a)[0]))

#pragma mark - File helpers

static ssize_t TLReadFull(int fd, void *buf, size_t len, off_t off) {
    uint8_t *p = (uint8_t *)buf;
    size_t done = 0;
    while (done < len) {
        ssize_t n = pread(fd, p + done, len - done, off + (off_t)done);
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (n == 0) break;
        done += (size_t)n;
    }
    return (ssize_t)done;
}

static BOOL TLWriteFull(int fd, const void *buf, size_t len, off_t off) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t done = 0;
    while (done < len) {
        ssize_t n = pwrite(fd, p + done, len - done, off + (off_t)done);
        if (n < 0) {
            if (errno == EINTR) continue;
            return NO;
        }
        done += (size_t)n;
    }
    return YES;
}

static NSString *TLHexDigest(const unsigned char *d, size_t n) {
    NSMutableString *s = [NSMutableString stringWithCapacity:n * 2];
    for (size_t i = 0; i < n; i++) [s appendFormat:@"%02x", d[i]];
    return s;
}

static NSString *TLFileMD5(NSString *path) {
    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return nil;
    CC_MD5_CTX ctx;
    CC_MD5_Init(&ctx);
    uint8_t *buf = malloc(1 << 20);
    if (!buf) { close(fd); return nil; }
    ssize_t n;
    BOOL ok = YES;
    while ((n = read(fd, buf, 1 << 20)) != 0) {
        if (n < 0) {
            if (errno == EINTR) continue;
            ok = NO;
            break;
        }
        CC_MD5_Update(&ctx, buf, (CC_LONG)n);
    }
    close(fd);
    free(buf);
    if (!ok) return nil;
    unsigned char d[CC_MD5_DIGEST_LENGTH];
    CC_MD5_Final(d, &ctx);
    return TLHexDigest(d, sizeof(d));
}

static BOOL TLWriteTrailingSHA1(int fd, off_t size) {
    if (size <= 20) return NO;
    CC_SHA1_CTX ctx;
    CC_SHA1_Init(&ctx);
    uint8_t *buf = malloc(1 << 20);
    if (!buf) return NO;
    off_t left = size - 20;
    off_t pos = 0;
    BOOL ok = YES;
    while (left > 0) {
        size_t want = (size_t)MIN((off_t)(1 << 20), left);
        ssize_t n = pread(fd, buf, want, pos);
        if (n < 0) {
            if (errno == EINTR) continue;
            ok = NO;
            break;
        }
        if (n == 0) { ok = NO; break; }
        CC_SHA1_Update(&ctx, buf, (CC_LONG)n);
        pos += n;
        left -= n;
    }
    free(buf);
    if (!ok) return NO;
    unsigned char d[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1_Final(d, &ctx);
    return TLWriteFull(fd, d, sizeof(d), size - 20);
}

static BOOL TLLooksPatched(int fd) {
    uint8_t b[4];
    for (size_t i = 0; i < TLL_ARRAY_LEN(kFuncPatches); i++) {
        if (TLReadFull(fd, b, 4, kFuncPatches[i].off) != 4) return NO;
        if (memcmp(b, kTrueRet, 4) != 0) return NO;
    }
    for (size_t i = 0; i < TLL_ARRAY_LEN(kJmpPatches); i++) {
        if (TLReadFull(fd, b, 3, kJmpPatches[i].off) != 3) return NO;
        if (memcmp(b, kJmpPatches[i].newb, 3) != 0) return NO;
    }
    return YES;
}

#pragma mark - Patch one bundle

BOOL TLPatchBundleAtPath(NSString *appBundlePath, BOOL *changed) {
    if (changed) *changed = NO;
    if (appBundlePath.length == 0) return NO;
    NSString *path = [appBundlePath stringByAppendingPathComponent:@"main.jsbundle"];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:path]) {
        TLLog(@"%@: main.jsbundle not found", appBundlePath);
        return NO;
    }

    int src = open(path.fileSystemRepresentation, O_RDONLY);
    if (src < 0) { TLLog(@"open main.jsbundle failed: %s", strerror(errno)); return NO; }

    struct stat st;
    if (fstat(src, &st) != 0) { TLLog(@"stat failed: %s", strerror(errno)); close(src); return NO; }
    if (st.st_size != kBundleSize) {
        TLLog(@"unsupported main.jsbundle size %lld (expected %lld); skip",
              (long long)st.st_size, (long long)kBundleSize);
        close(src);
        return NO;
    }
    if (TLLooksPatched(src)) {
        TLLog(@"main.jsbundle already patched: %@", path);
        close(src);
        return YES;
    }

    // 沙箱内的 App 进程通常写不了 App 包目录：先探一下写权限，避免每次启动都白算 130MB MD5
    if (access(path.fileSystemRepresentation, W_OK) != 0) {
        TLLog(@"main.jsbundle not writable (%s); need root patcher: reinstall deb with Tesla installed, "
              @"or run teslalivecam-patcher --patch-all as root", strerror(errno));
        close(src);
        return NO;
    }

    NSString *md5 = TLFileMD5(path);
    if (![md5 isEqualToString:[NSString stringWithUTF8String:kOriginalMD5]]) {
        TLLog(@"unsupported main.jsbundle md5=%@ (expected %s); skip", md5, kOriginalMD5);
        close(src);
        return NO;
    }

    for (size_t i = 0; i < TLL_ARRAY_LEN(kJmpPatches); i++) {
        uint8_t old[3] = {0};
        if (TLReadFull(src, old, 3, kJmpPatches[i].off) != 3 ||
            memcmp(old, kJmpPatches[i].oldb, 3) != 0) {
            TLLog(@"unexpected bytes at 0x%08x; abort patch", kJmpPatches[i].off);
            close(src);
            return NO;
        }
    }

    // 首次打补丁前保留一份原版，供卸载/回滚
    NSString *backup = [path stringByAppendingString:kBackupSuffix];
    if (![fm fileExistsAtPath:backup]) {
        NSError *err = nil;
        if (![fm copyItemAtPath:path toPath:backup error:&err]) {
            TLLog(@"backup failed (%@): %@", backup, err.localizedDescription);
            close(src);
            return NO;
        }
        TLLog(@"backup saved: %@", backup);
    }

    NSString *tmp = [path stringByAppendingString:kTempSuffix];
    unlink(tmp.fileSystemRepresentation);
    int dst = open(tmp.fileSystemRepresentation, O_RDWR | O_CREAT | O_TRUNC, 0644);
    if (dst < 0) {
        TLLog(@"create temp failed (%@): %s", tmp, strerror(errno));
        close(src);
        return NO;
    }

    BOOL ok = YES;
    uint8_t *buf = malloc(1 << 20);
    if (!buf) ok = NO;
    off_t pos = 0;
    while (ok && pos < st.st_size) {
        size_t want = (size_t)MIN((off_t)(1 << 20), st.st_size - pos);
        ssize_t n = pread(src, buf, want, pos);
        if (n < 0) { if (errno == EINTR) continue; ok = NO; break; }
        if (n == 0) { ok = NO; break; }
        if (!TLWriteFull(dst, buf, (size_t)n, pos)) { ok = NO; break; }
        pos += n;
    }
    free(buf);
    close(src);

    if (ok) {
        for (size_t i = 0; i < TLL_ARRAY_LEN(kFuncPatches); i++) {
            uint32_t len = kFuncPatches[i].len;
            uint8_t *body = calloc(1, len);
            if (!body) { ok = NO; break; }
            memcpy(body, kTrueRet, sizeof(kTrueRet));
            if (!TLWriteFull(dst, body, len, kFuncPatches[i].off)) ok = NO;
            free(body);
            if (!ok) break;
        }
    }
    if (ok) {
        for (size_t i = 0; i < TLL_ARRAY_LEN(kJmpPatches); i++) {
            if (!TLWriteFull(dst, kJmpPatches[i].newb, 3, kJmpPatches[i].off)) { ok = NO; break; }
        }
    }
    if (ok) ok = TLWriteTrailingSHA1(dst, st.st_size);
    if (ok && fsync(dst) != 0) ok = NO;
    close(dst);

    NSString *patchedMD5 = ok ? TLFileMD5(tmp) : nil;
    if (!ok || ![patchedMD5 isEqualToString:[NSString stringWithUTF8String:kPatchedMD5]]) {
        TLLog(@"patch failed (md5=%@), keeping original", patchedMD5);
        unlink(tmp.fileSystemRepresentation);
        return NO;
    }
    if (rename(tmp.fileSystemRepresentation, path.fileSystemRepresentation) != 0) {
        TLLog(@"rename failed: %s", strerror(errno));
        unlink(tmp.fileSystemRepresentation);
        return NO;
    }
    if (changed) *changed = YES;
    TLLog(@"main.jsbundle patched OK (md5=%@): %@", patchedMD5, path);
    return YES;
}

#pragma mark - Scan installed Tesla apps (root / CLI)

static NSArray<NSString *> *TLFindTeslaApps(void) {
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    // 宿主路径 + roothide/vroot 下指向真根的 /rootfs 路径
    NSArray<NSString *> *bases = @[
        @"/var/containers/Bundle/Application",
        @"/rootfs/var/containers/Bundle/Application",
    ];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSString *base in bases) {
        for (NSString *uuid in [fm contentsOfDirectoryAtPath:base error:nil]) {
            NSString *uuidDir = [base stringByAppendingPathComponent:uuid];
            BOOL isDir = NO;
            if (![fm fileExistsAtPath:uuidDir isDirectory:&isDir] || !isDir) continue;
            for (NSString *item in [fm contentsOfDirectoryAtPath:uuidDir error:nil]) {
                if (![item hasSuffix:@".app"]) continue;
                NSString *app = [uuidDir stringByAppendingPathComponent:item];
                NSString *real = [app stringByResolvingSymlinksInPath];
                if ([seen containsObject:real]) continue;
                NSString *infoPath = [app stringByAppendingPathComponent:@"Info.plist"];
                NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:infoPath];
                if (info == nil) continue;
                if (![info[@"CFBundleIdentifier"] isEqualToString:@"com.teslamotors.TeslaApp"]) continue;
                if (![fm fileExistsAtPath:[app stringByAppendingPathComponent:@"main.jsbundle"]]) continue;
                [seen addObject:real];
                [result addObject:app];
            }
        }
    }
    return result;
}

int TLPatchInstalledApps(void) {
    @autoreleasepool {
        NSArray<NSString *> *apps = TLFindTeslaApps();
        if (apps.count == 0) {
            TLLog(@"no installed Tesla app (com.teslamotors.TeslaApp) found under /var/containers/Bundle/Application");
            return 0;
        }
        for (NSString *app in apps) {
            TLLog(@"found Tesla app: %@", app);
            BOOL changed = NO;
            TLPatchBundleAtPath(app, &changed);
        }
        return 0;
    }
}
