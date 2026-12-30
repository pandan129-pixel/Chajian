// TLBundlePatch.m
//
// 对应上游 https://github.com/981773252/tesla-root-ios-live-camera-ipa 的
// tools/patch_ios_bundle.py，并扩展到本机 Tesla 4.64.1：
//
//   Tesla 4.63.5 (4961): size 130755079, orig md5 e57981d142202c119183483525663411,
//                        patched md5 4306efc42e047554a87ccfbd95469e93
//   Tesla 4.64.1 (5029): size 147321515, orig md5 d464fc0af01e259dd2db337d4087f4f5,
//                        patched md5 1fa89dcdaba9ae7a9a5314240e841cbd
//
// 改动：
//   - 4 个门控函数整体替换为 LoadConstTrue r0; Ret r0 (78 00 5c 00)
//   - 5 处横幅行 JmpFalse -> Jmp + Unreachable
//   - 重算末尾 20 字节 SHA1
//
// 只有原版 size + md5 完全匹配才动手；改完在临时文件上核对 patched md5 后再原子 rename。
// 沙箱内的 App 进程通常没有写 App 包目录的权限，实际写入由 deb postinst 以 root
// 调用 TLLPatcher --patch-all 完成；tweak 运行时也会尝试一次（某些越狱环境可行）。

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

#pragma mark - Version tables

#define TL_FUNC_COUNT 4
#define TL_JMP_COUNT  8

typedef struct {
    uint32_t off;
    uint32_t len;
} TLFuncPatch;

typedef struct {
    uint32_t off;
    uint8_t oldb[3];
    uint8_t newb[3];
} TLJmpPatch;

typedef struct {
    const char *name;
    off_t size;
    const char *origMD5;
    const char *patchedMD5;
    const char *legacyPatchedMD5; // 旧版全解锁包 md5（升级时需从 .orig 备份重打），可为 NULL
    const char *prevGatedMD5;     // 上一版入口门控包 md5（可直接在当前 bundle 上叠加新补丁），可为 NULL
    uint32_t guardedFuncOff;      // 新版要求保持原厂字节（!= LoadConstTrue）的函数偏移，0 表示无
    uint8_t funcCount;
    uint8_t jmpCount;
    TLFuncPatch funcs[TL_FUNC_COUNT];
    TLJmpPatch jmps[TL_JMP_COUNT];
} TLBundleVersion;

static const TLBundleVersion kVersions[] = {
    {
        // 上游 v5 基准：Tesla iOS 4.63.5 (4961)，保持上游完整 4 函数版本
        "4.63.5",
        130755079LL,
        "e57981d142202c119183483525663411",
        "4306efc42e047554a87ccfbd95469e93",
        NULL,
        NULL,
        0,
        4,
        5,
        {
            { 0x03B88A38, 101 }, // capableShowingWebcam (#101747)
            { 0x03D78936,  77 }, // shouldShowVehicleCameraRow (#115031)
            { 0x0322073D,  34 }, // isWebcamAvailable (#32311)
            { 0x041DA581, 170 }, // canShowWebcam (VehicleCamerasScreen, #141923)
        },
        {
            { 0x03D2D581, { 0x92, 0x71, 0x40 }, { 0x8E, 0x71, 0x00 } }, // VehicleChargingBalanceRow (+0x109a)
            { 0x03D2DCB2, { 0x92, 0x3C, 0x18 }, { 0x8E, 0x3C, 0x00 } }, // DismissableSecureYourAccountPromptRow (+0x17cb)
            { 0x03D2DCF4, { 0x92, 0x24, 0x16 }, { 0x8E, 0x24, 0x00 } }, // FinancingOverduePayment (+0x180d)
            { 0x03D2DD1E, { 0x92, 0x29, 0x15 }, { 0x8E, 0x29, 0x00 } }, // FinancingLeaseReturnBanner (+0x1837)
            { 0x03D2DD4D, { 0x92, 0x24, 0x11 }, { 0x8E, 0x24, 0x00 } }, // FinancingIDVerificationBanner (+0x1866)
        },
    },
    {
        // 本机 2026-12-28 实测版本：Tesla iOS 4.64.1 (5029)
        // 函数 ID：capableShowingWebcam #109262, shouldShowVehicleCameraRow #124090,
        //         isWebcamAvailable #39100, VehicleCamerasScreen canShowWebcam #159347,
        //         VehicleCTARow #121794 (base 0x047A3667, 7683 B)
        //
        // 1.0.5 哨兵门控（修 1.0.4 入口不出现）：
        //   4.64.1 的 VehicleCameraStaticProps(#124093) 在 CN 分支里根本不调用 isWebcamAvailable，
        //   canUseCamera 恒 false，导致保原厂 shouldShowVehicleCameraRow 时入口永远不出现。
        //   因此保留 shouldShowVehicleCameraRow 主体，但绕过它的 3 个前置门控，只保留最后的
        //   (sentryModeEnabled || (supportsSentryCamWithDogMode && dogModeEnabled)) 判断：
        //     +0x09 JmpFalse supportsWebcamInteriorOnly/supportsSelfieCamera 检查 → Jmp 跳过
        //     +0x1f JmpFalse canUseCamera → JmpTrue +3（空跳，继续执行）
        //     +0x28 JmpFalse phoneKeyAuthorized → JmpTrue +3（空跳，继续执行）
        //   结果：入口只在哨兵模式或（车辆支持且开启）宠物模式时出现。
        //   其余 3 个门控保留：capableShowingWebcam / isWebcamAvailable 解锁 CN；
        //   canShowWebcam 仅作用于已进入的预览页，不影响首页入口是否显示。
        "4.64.1",
        147321515LL,
        "d464fc0af01e259dd2db337d4087f4f5",
        "de85f2c4c2e15f2379e985dfb90dc629",
        "1fa89dcdaba9ae7a9a5314240e841cbd", // 1.0.2 全解锁包，升级时从 .orig 重打
        "7a6ddc783db892ed57c31a253f487d12", // 1.0.4 入口门控包，可直接叠加本次 3 处小补丁
        0,
        3,
        8,
        {
            { 0x045BB97D, 101 }, // capableShowingWebcam
            { 0x03C4442B,  34 }, // isWebcamAvailable
            { 0x04DBAA08, 213 }, // canShowWebcam (VehicleCamerasScreen, 多了 _isAppActive 检查)
            { 0, 0 },
        },
        {
            { 0x047A4A36, { 0x92, 0x71, 0x46 }, { 0x8E, 0x71, 0x00 } }, // VehicleChargingBalanceRow (idx 7, +0x13cf)
            { 0x047A5185, { 0x92, 0x3C, 0x18 }, { 0x8E, 0x3C, 0x00 } }, // DismissableSecureYourAccountPromptRow (idx 30, +0x1b1e)
            { 0x047A51C7, { 0x92, 0x24, 0x16 }, { 0x8E, 0x24, 0x00 } }, // FinancingOverduePayment (idx 31, +0x1b60)
            { 0x047A51F1, { 0x92, 0x29, 0x15 }, { 0x8E, 0x29, 0x00 } }, // FinancingLeaseReturnBanner (idx 32, +0x1b8a)
            { 0x047A5220, { 0x92, 0x24, 0x11 }, { 0x8E, 0x24, 0x00 } }, // FinancingIDVerificationBanner (idx 33, +0x1bb9)
            // shouldShowVehicleCameraRow (base 0x047EF5B9, #124090) 内的 3 处门控调整：
            { 0x047EF5C2, { 0x92, 0x10, 0x00 }, { 0x8E, 0x10, 0x00 } }, // +0x09 JmpFalse interior/selfie → Jmp +0x10 → 0x19
            { 0x047EF5D8, { 0x92, 0x09, 0x00 }, { 0x90, 0x03, 0x00 } }, // +0x1f JmpFalse canUseCamera → JmpTrue +3（空跳）
            { 0x047EF5E1, { 0x92, 0x23, 0x00 }, { 0x90, 0x03, 0x00 } }, // +0x28 JmpFalse phoneKeyAuthorized → JmpTrue +3（空跳）
        },
    },
};

static const uint8_t kTrueRet[4] = { 0x78, 0x00, 0x5c, 0x00 };
static NSString *const kBackupSuffix = @".teslalivecam.orig";
static NSString *const kTempSuffix   = @".teslalivecam.tmp";

#define TL_ARRAY_LEN(a) (sizeof(a) / sizeof((a)[0]))

static const TLBundleVersion *TLVersionForSize(off_t size) {
    for (size_t i = 0; i < TL_ARRAY_LEN(kVersions); i++) {
        if (kVersions[i].size == size) return &kVersions[i];
    }
    return NULL;
}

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

static BOOL TLLooksPatched(int fd, const TLBundleVersion *ver) {
    uint8_t b[4];
    for (size_t i = 0; i < ver->funcCount; i++) {
        if (TLReadFull(fd, b, 4, ver->funcs[i].off) != 4) return NO;
        if (memcmp(b, kTrueRet, 4) != 0) return NO;
    }
    for (size_t i = 0; i < ver->jmpCount; i++) {
        if (TLReadFull(fd, b, 3, ver->jmps[i].off) != 3) return NO;
        if (memcmp(b, ver->jmps[i].newb, 3) != 0) return NO;
    }
    // 入口门控版要求该函数仍是原厂字节；旧的 1.0.2 全解锁包这里是 78 00 5c 00，不能当成已补丁
    if (ver->guardedFuncOff != 0) {
        if (TLReadFull(fd, b, 4, ver->guardedFuncOff) != 4) return NO;
        if (memcmp(b, kTrueRet, 4) == 0) return NO;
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

    const TLBundleVersion *ver = TLVersionForSize(st.st_size);
    if (ver == NULL) {
        TLLog(@"unsupported main.jsbundle size %lld (supported: 130755079 / 147321515); skip",
              (long long)st.st_size);
        close(src);
        return NO;
    }
    if (TLLooksPatched(src, ver)) {
        TLLog(@"main.jsbundle already patched (Tesla %s): %@", ver->name, path);
        close(src);
        return YES;
    }

    // 我们通过“同目录临时文件 + rename”替换，需要的是 App 包目录写权限，不是
    // main.jsbundle 本身的写权限（App Store 安装的 bundle 属主是 _installd，直接看
    // 文件 W_OK 会得到 EPERM）。直接实测建临时文件，既能判断沙箱写权限，也能提前
    // 挡住沙箱内 App 进程每次启动白算 130MB MD5。
    NSString *tmp = [path stringByAppendingString:kTempSuffix];
    unlink(tmp.fileSystemRepresentation);
    int probe = open(tmp.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL, 0644);
    if (probe < 0) {
        TLLog(@"app bundle dir not writable (create temp: %s; uid=%d euid=%d); need root patcher: "
              @"reinstall deb with Tesla installed, or run teslalivecam-patcher --patch-all as root",
              strerror(errno), getuid(), geteuid());
        close(src);
        return NO;
    }
    close(probe);
    unlink(tmp.fileSystemRepresentation);

    NSString *md5 = TLFileMD5(path);
    BOOL inPlaceUpgrade = NO;
    if (![md5 isEqualToString:[NSString stringWithUTF8String:ver->origMD5]]) {
        BOOL isLegacy = (ver->legacyPatchedMD5 != NULL &&
                         [md5 isEqualToString:[NSString stringWithUTF8String:ver->legacyPatchedMD5]]);
        BOOL isPrevGated = (ver->prevGatedMD5 != NULL &&
                            [md5 isEqualToString:[NSString stringWithUTF8String:ver->prevGatedMD5]]);
        if (isLegacy) {
            // 1.0.2 全解锁包：shouldShowVehicleCameraRow 已被覆盖成 true，不能直接改；
            // 从 .orig 原始备份重新打新版补丁。
            NSString *backup = [path stringByAppendingString:kBackupSuffix];
            NSString *backupMD5 = [fm fileExistsAtPath:backup] ? TLFileMD5(backup) : nil;
            if (![backupMD5 isEqualToString:[NSString stringWithUTF8String:ver->origMD5]]) {
                TLLog(@"legacy patched bundle detected (md5=%@) but original backup missing/invalid (%@); "
                      @"cannot re-patch, skip", md5, backup);
                close(src);
                return NO;
            }
            close(src);
            src = open(backup.fileSystemRepresentation, O_RDONLY);
            if (src < 0) {
                TLLog(@"open original backup failed (%@): %s", backup, strerror(errno));
                return NO;
            }
            TLLog(@"legacy patched bundle detected (md5=%@), re-patching from original backup", md5);
        } else if (isPrevGated) {
            // 1.0.4 入口门控包：shouldShowVehicleCameraRow 还是原厂字节，只需叠加本次 3 处小补丁
            inPlaceUpgrade = YES;
            TLLog(@"previous gated bundle detected (md5=%@), applying incremental patches in place", md5);
        } else {
            TLLog(@"unsupported main.jsbundle md5=%@ for size %lld, Tesla %s expects %s; skip",
                  md5, (long long)st.st_size, ver->name, ver->origMD5);
            close(src);
            return NO;
        }
    }

    if (!inPlaceUpgrade) {
        // 原始输入（或原版备份）必须匹配每处旧字节
        for (size_t i = 0; i < ver->jmpCount; i++) {
            uint8_t old[3] = {0};
            if (TLReadFull(src, old, 3, ver->jmps[i].off) != 3 ||
                memcmp(old, ver->jmps[i].oldb, 3) != 0) {
                TLLog(@"unexpected bytes at 0x%08x (Tesla %s); abort patch", ver->jmps[i].off, ver->name);
                close(src);
                return NO;
            }
        }
    }

    // 首次打补丁前保留一份原版，供卸载/回滚
    NSString *backup = [path stringByAppendingString:kBackupSuffix];
    if (![fm fileExistsAtPath:backup]) {
        if (inPlaceUpgrade) {
            TLLog(@"warning: original backup missing (%@) during in-place upgrade; keep no backup", backup);
        } else {
            NSError *err = nil;
            if (![fm copyItemAtPath:path toPath:backup error:&err]) {
                TLLog(@"backup failed (%@): %@", backup, err.localizedDescription);
                close(src);
                return NO;
            }
            TLLog(@"backup saved: %@", backup);
        }
    }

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
        for (size_t i = 0; i < ver->funcCount; i++) {
            uint32_t len = ver->funcs[i].len;
            uint8_t *body = calloc(1, len);
            if (!body) { ok = NO; break; }
            memcpy(body, kTrueRet, sizeof(kTrueRet));
            if (!TLWriteFull(dst, body, len, ver->funcs[i].off)) ok = NO;
            free(body);
            if (!ok) break;
        }
    }
    if (ok) {
        for (size_t i = 0; i < ver->jmpCount; i++) {
            if (!TLWriteFull(dst, ver->jmps[i].newb, 3, ver->jmps[i].off)) { ok = NO; break; }
        }
    }
    if (ok) ok = TLWriteTrailingSHA1(dst, st.st_size);
    if (ok && fsync(dst) != 0) ok = NO;
    close(dst);

    NSString *patchedMD5 = ok ? TLFileMD5(tmp) : nil;
    if (!ok || ![patchedMD5 isEqualToString:[NSString stringWithUTF8String:ver->patchedMD5]]) {
        TLLog(@"patch failed for Tesla %s (md5=%@), keeping original", ver->name, patchedMD5);
        unlink(tmp.fileSystemRepresentation);
        return NO;
    }
    if (rename(tmp.fileSystemRepresentation, path.fileSystemRepresentation) != 0) {
        TLLog(@"rename failed: %s", strerror(errno));
        unlink(tmp.fileSystemRepresentation);
        return NO;
    }
    if (changed) *changed = YES;
    TLLog(@"main.jsbundle patched OK (Tesla %s, md5=%@): %@", ver->name, patchedMD5, path);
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
