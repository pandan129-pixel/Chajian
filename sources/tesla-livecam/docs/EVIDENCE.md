# 离线验证记录（2026-12-28）

设备 `.20`（DEVICE_IP）与 `.28`（DEVICE_IP）构建时均 SSH 不可达，**未上机验证**。
以下为可复现的本地验证。

## 1. 上游 release v5 IPA 真数据比对

从 `https://github.com/981773252/tesla-root-ios-live-camera-ipa/releases/download/v5/Tesla-4.63.5-LiveCam-v5.ipa`
下载 680,916,098 B，解出 `Payload/TeslaV4Unreal.app/main.jsbundle`：

```
size   130755079
md5    4306efc42e047554a87ccfbd95469e93       （与上游文档一致）
tail   sha1(file[:-20]) == file[-20:]        True
0x03B88A38 101B  78 00 5c 00 ... 其余全 0     （4 个函数均如此）
0x03D2D581  92 71 40 -> 8e 71 00  OK
0x03D2DCB2  92 3c 18 -> 8e 3c 00  OK
0x03D2DCF4  92 24 16 -> 8e 24 00  OK
0x03D2DD1E  92 29 15 -> 8e 29 00  OK
0x03D2DD4D  92 24 11 -> 8e 24 00  OK
```

`src/TLBundlePatch.m` 里的 4 个函数偏移/长度、5 组 old/new 字节、原版/v5 md5、文件大小都由脚本与上游
`tools/patch_ios_bundle.py`、`docs/technical.md` 逐项断言一致。

## 2. Tesla 主程序二进制核对（同一个 v5 IPA）

```
file Payload/TeslaV4Unreal.app/TeslaV4Unreal
  Mach-O 64-bit executable arm64
LC_BUILD_VERSION minos 17.0
CFBundleIdentifier com.teslamotors.TeslaApp
CFBundleShortVersionString 4.63.5
CFBundleExecutable TeslaV4Unreal

xcrun dyld_info -fixups Payload/TeslaV4Unreal.app/TeslaV4Unreal | grep SecItem
  __DATA_CONST __got 0x103B7A808 bind Security/_SecItemAdd
  __DATA_CONST __got 0x103B7A810 bind Security/_SecItemCopyMatching
  __DATA_CONST __got 0x103B7A818 bind Security/_SecItemDelete
  __DATA_CONST __got 0x103B7A820 bind Security/_SecItemUpdate
```

与 `TeslaLiveCam.m` 的 `SLOT_ADD/COPY/DELETE/UPDATE`（减 `__TEXT vmaddr 0x100000000`）完全一致；
二进制是 thin arm64，不存在 arm64e PAC 槽位差异。

## 3. 端到端合成补丁测试（130,755,079 B 合成文件）

用与真机相同大小、在 4 个函数/5 个跳转位置放好原始/目标字节的合成文件，将常量临时替换为合成 md5 后分别跑：

- macOS 编译的同一个 `TLBundlePatch.m + TLLPatcher.m`（`--patch`）
- `packaging/teslalivecam-patch.sh`（用 macOS 的 `md5sum`/`sha1sum` 包装脚本替代 coreutils）

结果：

```
原生工具:
  backup saved: Test.app/main.jsbundle.teslalivecam.orig
  main.jsbundle patched OK (md5=836151b60c7152c789b5c29686989ca1)
  cmp Test.app/main.jsbundle expected.jsbundle   -> 完全相同
  backup md5 与原始一致；临时文件无残留
  第二次运行 -> already patched，幂等

bash 脚本:
  cmp ... main.jsbundle expected               -> 完全相同
  第二次运行 -> already patched

错误路径:
  原版 md5 不匹配（改 0x03D2D581 一个字节）→ "unsupported main.jsbundle md5=...; skip"，文件不动
  v5 真 bundle 直接传入                  → "already patched"，md5 不变
  --patch-all 找不到 App                 → "no installed Tesla app ..."，退出 0
```

## 4. 产物静态检查

```
lipo -info build/TeslaLiveCam.dylib       arm64 arm64e
lipo -info build/teslalivecam-patcher     arm64 arm64e
codesign -d --entitlements :- build/teslalivecam-patcher
  com.apple.private.security.no-sandbox = true
  platform-application = true
nm -u build/TeslaLiveCam.dylib | grep SecTask
  _SecTaskCopyValueForEntitlement
  _SecTaskCreateFromSelf
```

deb 内容（`ar t` / `tar -tzvf`）：

```
control.tar.gz: ./control ./postinst(755) ./postrm(755)
data.tar.gz (roothide):
  usr/lib/TweakInject/TeslaLiveCam.dylib (755)
  usr/lib/TweakInject/TeslaLiveCam.plist (644, filter com.teslamotors.TeslaApp)
  usr/libexec/teslalivecam-patcher (755)
  usr/libexec/teslalivecam-patch.sh (755)
data.tar.gz (rootless):
  以上路径全部在 var/jb/ 下
```
