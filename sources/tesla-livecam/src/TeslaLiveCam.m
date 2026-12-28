// TeslaLiveCam.m
//
// 注入 com.teslamotors.TeslaApp（Tesla iOS 4.63.5）的越狱插件：
//   1. 钥匙串修复（等价于上游 TeslaKeychainFix.dylib）：
//      改写主程序 __DATA_CONST,__got 中 4 个 SecItem* 槽位，删掉参数里的
//      kSecAttrAccessGroup，回退到默认钥匙串组。
//      与上游不同：先检查自身 entitlements，已授权该 access group（如保留原权限
//      的安装方式）则不改参数，避免把已有钥匙串数据切到默认组。
//   2. 尝试在运行时给 main.jsbundle 打门控补丁（实际写入通常由 deb postinst
//      以 root 调用 TLLPatcher 完成；沙箱内写 App 包目录一般会被拒绝）。

#import "TLBundlePatch.h"
#import <Security/Security.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach/mach.h>
#include <dlfcn.h>
#include <unistd.h>
#include <string.h>
#include <ptrauth.h>

#pragma mark - Keychain access-group fix

typedef struct __SecTask *SecTaskRef;
extern SecTaskRef SecTaskCreateFromSelf(CFAllocatorRef allocator);
extern CFTypeRef SecTaskCopyValueForEntitlement(SecTaskRef task, CFStringRef entitlement, CFErrorRef *error);

extern OSStatus SecItemAdd(CFDictionaryRef attributes, CFTypeRef *result);
extern OSStatus SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result);
extern OSStatus SecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributesToUpdate);
extern OSStatus SecItemDelete(CFDictionaryRef query);

static CFStringRef TLGetAccessGroupKey(void) {
    static CFStringRef key = NULL;
    if (key == NULL) {
        void *sym = dlsym(RTLD_DEFAULT, "kSecAttrAccessGroup");
        if (sym != NULL) key = *(CFStringRef const *)sym;
        if (key == NULL) key = CFSTR("agrp");
    }
    return key;
}

// 当前 App 的签名是否本来就授权了请求里的 access group
static BOOL TLGroupIsAuthorized(CFDictionaryRef dict) {
    CFStringRef key = TLGetAccessGroupKey();
    if (key == NULL) return NO;
    CFTypeRef group = CFDictionaryGetValue(dict, key);
    if (group == NULL) return YES; // 没带 access group，无需处理

    SecTaskRef task = SecTaskCreateFromSelf(kCFAllocatorDefault);
    if (task == NULL) return NO;
    CFTypeRef groups = SecTaskCopyValueForEntitlement(task, CFSTR("keychain-access-groups"), NULL);
    CFRelease(task);

    BOOL authorized = NO;
    if (groups != NULL) {
        if (CFGetTypeID(groups) == CFArrayGetTypeID()) {
            CFArrayRef arr = (CFArrayRef)groups;
            CFIndex count = CFArrayGetCount(arr);
            for (CFIndex i = 0; i < count; i++) {
                CFTypeRef item = CFArrayGetValueAtIndex(arr, i);
                if (item != NULL && CFEqual(item, group)) { authorized = YES; break; }
            }
        } else if (CFEqual(groups, group)) {
            authorized = YES;
        }
        CFRelease(groups);
    }
    return authorized;
}

static CFDictionaryRef TLWithoutAccessGroup(CFDictionaryRef d, CFMutableDictionaryRef *out) {
    *out = NULL;
    if (d == NULL) return NULL;
    CFStringRef key = TLGetAccessGroupKey();
    if (key == NULL) return d;
    if (CFDictionaryGetValue(d, key) == NULL) return d;
    if (TLGroupIsAuthorized(d)) return d; // 已授权：保留原 access group

    CFMutableDictionaryRef m = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, d);
    if (m == NULL) return d;
    CFDictionaryRemoveValue(m, key);
    *out = m;
    return (CFDictionaryRef)m;
}

static OSStatus (*orig_add)(CFDictionaryRef, CFTypeRef *);
static OSStatus (*orig_copy)(CFDictionaryRef, CFTypeRef *);
static OSStatus (*orig_update)(CFDictionaryRef, CFDictionaryRef);
static OSStatus (*orig_delete)(CFDictionaryRef);

static OSStatus tl_add(CFDictionaryRef attrs, CFTypeRef *result) {
    CFMutableDictionaryRef tmp = NULL;
    CFDictionaryRef a = TLWithoutAccessGroup(attrs, &tmp);
    OSStatus r = orig_add ? orig_add(a, result) : -34018;
    if (tmp) CFRelease(tmp);
    return r;
}

static OSStatus tl_copy(CFDictionaryRef query, CFTypeRef *result) {
    CFMutableDictionaryRef tmp = NULL;
    CFDictionaryRef q = TLWithoutAccessGroup(query, &tmp);
    OSStatus r = orig_copy ? orig_copy(q, result) : -34018;
    if (tmp) CFRelease(tmp);
    return r;
}

static OSStatus tl_update(CFDictionaryRef query, CFDictionaryRef attrs) {
    CFMutableDictionaryRef t1 = NULL, t2 = NULL;
    CFDictionaryRef q = TLWithoutAccessGroup(query, &t1);
    CFDictionaryRef a = TLWithoutAccessGroup(attrs, &t2);
    OSStatus r = orig_update ? orig_update(q, a) : -34018;
    if (t1) CFRelease(t1);
    if (t2) CFRelease(t2);
    return r;
}

static OSStatus tl_delete(CFDictionaryRef query) {
    CFMutableDictionaryRef tmp = NULL;
    CFDictionaryRef q = TLWithoutAccessGroup(query, &tmp);
    OSStatus r = orig_delete ? orig_delete(q) : -34018;
    if (tmp) CFRelease(tmp);
    return r;
}

// 已知 Tesla 版本的 __DATA_CONST,__got 中 4 个 SecItem* 槽位（相对 Mach-O 头）
//   4.63.5 / 4.64.1 均由对应真机 Arm64 主程序 dyld_info -fixups 核对得到
typedef struct {
    const char *name;
    uintptr_t add;
    uintptr_t copy;
    uintptr_t del;
    uintptr_t update;
} TLGotLayout;

static const TLGotLayout kGotLayouts[] = {
    { "4.63.5", 0x3b7a808UL, 0x3b7a810UL, 0x3b7a818UL, 0x3b7a820UL },
    { "4.64.1", 0x3cde228UL, 0x3cde230UL, 0x3cde238UL, 0x3cde240UL },
};

static uintptr_t TLStripPtr(const void *p) {
    return (uintptr_t)ptrauth_strip(p, ptrauth_key_function_pointer);
}

// RootHide/roothide 会在 image 0 注入 systemhook dylib，不能假设 image 0 是主程序；
// 遍历 _dyld image list，取第一个 MH_EXECUTE（App 主二进制）。
static const struct mach_header_64 *TLMainExecutableHeader(void) {
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const struct mach_header_64 *hdr =
            (const struct mach_header_64 *)_dyld_get_image_header(i);
        if (hdr != NULL && hdr->magic == MH_MAGIC_64 && hdr->filetype == MH_EXECUTE) {
            return hdr;
        }
    }
    return NULL;
}

static BOOL TLSlotMatches(const struct mach_header_64 *hdr, uintptr_t off, const char *name) {
    uintptr_t addr = (uintptr_t)hdr + off;
    void *bound = NULL;
    memcpy(&bound, (const void *)addr, sizeof(bound));
    void *expected = dlsym(RTLD_DEFAULT, name);
    if (bound == NULL || expected == NULL) return NO;
    return TLStripPtr(bound) == TLStripPtr(expected);
}

static void TLHookSlot(const struct mach_header_64 *hdr, uintptr_t off, const char *name,
                       void *replacement, void **origStore) {
    uintptr_t addr = (uintptr_t)hdr + off;
    void *bound = NULL;
    memcpy(&bound, (const void *)addr, sizeof(bound));
    long ps = getpagesize();
    uintptr_t page = addr & ~(uintptr_t)(ps - 1);
    kern_return_t kr = vm_protect(mach_task_self(), (vm_address_t)page, (vm_size_t)ps, false,
                                  VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr != KERN_SUCCESS) {
        TLLog(@"vm_protect RW failed (%d) for %s; skip", kr, name);
        return;
    }
    *origStore = bound;
    void *repl = replacement;
    memcpy((void *)addr, &repl, sizeof(repl));
    vm_protect(mach_task_self(), (vm_address_t)page, (vm_size_t)ps, false,
               VM_PROT_READ | VM_PROT_WRITE);
    TLLog(@"keychain hook installed: %s (slot offset 0x%lx)", name, (unsigned long)off);
}

static void TLInstallKeychainFix(void) {
    const struct mach_header_64 *hdr = TLMainExecutableHeader();
    if (hdr == NULL) {
        TLLog(@"main executable header not found in dyld image list; skip keychain hook");
        return;
    }
    const TLGotLayout *layout = NULL;
    for (size_t i = 0; i < sizeof(kGotLayouts) / sizeof(kGotLayouts[0]); i++) {
        const TLGotLayout *l = &kGotLayouts[i];
        if (TLSlotMatches(hdr, l->add, "SecItemAdd") &&
            TLSlotMatches(hdr, l->copy, "SecItemCopyMatching") &&
            TLSlotMatches(hdr, l->del, "SecItemDelete") &&
            TLSlotMatches(hdr, l->update, "SecItemUpdate")) {
            layout = l;
            break;
        }
    }
    if (layout == NULL) {
        TLLog(@"no known SecItem GOT layout matches this Tesla binary (supported: 4.63.5 / 4.64.1); skip");
        return;
    }
    TLLog(@"matched Tesla %s SecItem GOT layout", layout->name);
    TLHookSlot(hdr, layout->add,    "SecItemAdd",          (void *)tl_add,    (void **)&orig_add);
    TLHookSlot(hdr, layout->copy,   "SecItemCopyMatching", (void *)tl_copy,   (void **)&orig_copy);
    TLHookSlot(hdr, layout->del,    "SecItemDelete",       (void *)tl_delete, (void **)&orig_delete);
    TLHookSlot(hdr, layout->update, "SecItemUpdate",       (void *)tl_update, (void **)&orig_update);
}

#pragma mark - Constructor

__attribute__((constructor))
static void TeslaLiveCamInit(void) {
    @autoreleasepool {
        NSBundle *bundle = [NSBundle mainBundle];
        TLLog(@"loaded (bundle=%@)", bundle.bundleIdentifier);
        TLInstallKeychainFix();
        if ([bundle.bundleIdentifier isEqualToString:@"com.teslamotors.TeslaApp"]) {
            BOOL changed = NO;
            BOOL ok = TLPatchBundleAtPath(bundle.bundlePath, &changed);
            if (!ok) {
                TLLog(@"main.jsbundle is not patched (unsupported Tesla version, sandbox write denied, "
                      @"or postinst skipped). Supported: Tesla 4.63.5 / 4.64.1. Reinstall this deb "
                      @"with Tesla installed, or run 'teslalivecam-patcher --patch-all' as root.");
            } else if (changed) {
                TLLog(@"main.jsbundle patched at runtime (will apply on next launch)");
            }
        }
    }
}
