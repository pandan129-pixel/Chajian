// TLLPatcher.m
// root CLI：给已安装的 Tesla 4.63.5 App 打 main.jsbundle 补丁。
//   teslalivecam-patcher --patch-all
//   teslalivecam-patcher --patch <path/to/TeslaV4Unreal.app>
#import "TLBundlePatch.h"
#include <string.h>

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc >= 2 && strcmp(argv[1], "--patch-all") == 0) {
            return TLPatchInstalledApps();
        }
        if (argc >= 3 && strcmp(argv[1], "--patch") == 0) {
            NSString *app = [NSString stringWithUTF8String:argv[2]];
            BOOL changed = NO;
            BOOL ok = TLPatchBundleAtPath(app, &changed);
            return ok ? 0 : 1;
        }
        fprintf(stderr, "usage: %s --patch-all | --patch <Tesla.app>\n", argv[0]);
        return 2;
    }
}
