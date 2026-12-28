// TLBundlePatch.h
// Tesla 4.63.5 (Hermes v96) main.jsbundle 门控补丁：运行时 / 离线 CLI 共用。
#import <Foundation/Foundation.h>

FOUNDATION_EXPORT void TLLog(NSString *fmt, ...);

// 对单个 .app 目录里的 main.jsbundle 打补丁。
// 返回 YES 表示已是补丁版或本次成功打上；*changed 表示本次是否真的改写了文件。
FOUNDATION_EXPORT BOOL TLPatchBundleAtPath(NSString *appBundlePath, BOOL *changed);

// 扫描 /var/containers/Bundle/Application 下已安装的 Tesla App 并逐个打补丁（root 运行）。
FOUNDATION_EXPORT int TLPatchInstalledApps(void);
