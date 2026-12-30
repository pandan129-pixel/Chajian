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

---

## 5. 复验（2026-12-28 11:30，1.0.1）

对照工作区历史插件踩坑记录重查：

- `jbb/docs/S19-...open-bugs.md` §5.4（root 工具必须在 jbroot 内 + entitlements 签名 +
  trustcache）、§5.5（jbroot 进程写宿主路径可能不落盘）、§5.6（日志读不到，用文件/stdout）
- `jbb/docs/ref/apelin-tweak-rules-handoff-2026-10-25.md` R1–R17（签名顺序、双架构、
  filter 命名、三个世界的路径拼写、权限按进程、特权进程 DISABLE_TWEAKS、打包即校验）
- `xianyu-duo/HANDOFF.md`（真机 hook 崩溃教训）、`amap-splash/README.md`（架构错误教训）、
  `repo/README.md` §7（版本/架构/依赖规则）

本轮发现并修复（1.0.1）：

1. **postinst 的 PATH**：shell 兜底脚本原来直接 `command -v md5sum`，dpkg postinst 环境
   PATH 未必含 `/var/jb/usr/bin`，coreutils 可能找不到 → 脚本开头主动追加
   `/var/jb/usr/bin`、`/var/jb/bin`、`/usr/bin`、`/bin`、`/rootfs/var/jb/usr/bin`。
2. **维护进程被注入**：postinst 增加 `export DISABLE_TWEAKS=1`。
3. **RootHide/vroot 宿主路径**：补丁/还原同时尝试 `/var/containers/Bundle/Application` 与
   `/rootfs/var/containers/Bundle/Application`；原生 helper 用 `stringByResolvingSymlinksInPath`
   去重；脚本第二次命中会按 patched md5 跳过。
4. 版本号升到 `1.0.1` 重新打包（旧 `1.0.0` 保留在 `dist/`，源里由 `repo.py` 自动选最新并 prune）。

本轮复验结果：

- 常量复核（对上游 `tools/patch_ios_bundle.py`、`docs/technical.md`、真 v5 `main.jsbundle`）：
  4 个函数偏移/大小、5 处 old/new 字节、size `130755079`、原版/v5 md5、末尾 SHA1 全部一致。
- `xcrun dyld_info -fixups` 对真实 `TeslaV4Unreal`（arm64 thin，minos 17.0）：
  `__got 0x103B7A808/810/818/820` → `SecItemAdd/CopyMatching/Delete/Update` 一致。
- `machocheck --expect-arch arm64,arm64e --strict-arch`：dylib 与 helper 均 PASS；
  `--require-entitlement platform-application --require-entitlement com.apple.private.security.no-sandbox`：
  helper 两个切片都 PASS（真实 XML+DER 回读）；`--check-filter`：`TeslaLiveCam.plist` PASS；
  `strings` 搜索无 `/Users/`、`/private/var/folders` 等构建路径泄漏。
- `clang --analyze`（iOS arm64）：三个源文件无告警；`sh -n`/`bash -n`/`py_compile` 全过。
- 合成 130,755,079 B 文件（改用 1.0.1 源码与脚本重跑）：
  - 原生工具与 bash 脚本输出均与 Python 参考逐字节一致；
  - 原生备份 md5 等于原版；二次运行均输出 `already patched`；
  - md5 不匹配文件：原生输出 `unsupported ... skip`，文件 md5 不变；
  - 模拟 postrm `cat backup > main.jsbundle` + 删备份：md5 回到原始值。
- 1.0.1 deb 结构/权限复核：control/postinst/postrm/dylib/patcher/patch.sh 为 755，plist 为 644；
  `Ar` 成员 `debian-binary` + `control.tar.gz` + `data.tar.gz`；roothide 布局无前缀，
  rootless 全部在 `var/jb/` 下。
- 仍未做：真机（`.28`）安装与功能验证（设备离线）。

---

## 6. `.28` 真机验证（设备时间 2026-12-29 03:38 ~ 04:00，版本 1.0.2）

设备：iPhone 15 Pro（iPhone16,1）/ iOS 17.0 (21A327) / Relaxin + roothide，SSH 已开。
设备实际安装的是 **Tesla 4.64.1 (5029)**（不是 4.63.5）：

- bundle: `Payload` 实际路径 `/var/containers/Bundle/Application/A57D0264-FC6D-4E62-9CB7-481796110DD4/TeslaV4Unreal.app`
- 主程序：`TeslaV4Unreal`，thin arm64，72 MB，md5 `2931a42548bfaed23c84de1152776c1e`
- `Info.plist`: CFBundleIdentifier `com.teslamotors.TeslaApp`，4.64.1 (5029)，MinimumOS 17.0
- `main.jsbundle`: 147,321,515 B，md5 `d464fc0af01e259dd2db337d4087f4f5`，Hermes v96，末尾 SHA1 有效
- `xcrun dyld_info -fixups`（拉回 Mac 后对 4.64.1 真二进制）：
  `0x103CDE228/230/238/240` → `SecItemAdd / CopyMatching / Delete / Update`
- 用 hermes-dec（git clone P1sec/hermes-dec，Python 3.15 运行）解析 4.64.1 bundle：
  - `capableShowingWebcam` #109262 @ 0x045BB97D 101B
  - `shouldShowVehicleCameraRow` #124090 @ 0x047EF5B9 77B
  - `isWebcamAvailable` #39100 @ 0x03C4442B 34B
  - `canShowWebcam`（VehicleCamerasScreen，#159347）@ 0x04DBAA08 213B（另一个 #39101 为通用门控，未用）
  - `VehicleCTARow` #121794 @ 0x047A3667 7683B，5 处 JmpFalse 绝对偏移与旧字节：
    - `0x047A4A36`: `92 71 46` → `8e 71 00`（ChargingBalance，idx 7，+0x13cf）
    - `0x047A5185`: `92 3c 18` → `8e 3c 00`（DismissableSecure，idx 30，+0x1b1e）
    - `0x047A51C7`: `92 24 16` → `8e 24 00`（FinancingOverdue，idx 31，+0x1b60）
    - `0x047A51F1`: `92 29 15` → `8e 29 00`（FinancingLeaseReturn，idx 32，+0x1b8a）
    - `0x047A5220`: `92 24 11` → `8e 24 00`（FinancingIDVerification，idx 33，+0x1bb9）
  - 4.64.1 参考补丁后 md5：`1fa89dcdaba9ae7a9a5314240e841cbd`（1.0.2 原生/脚本/设备产物均一致）

真机发现并修复的问题（均已在 1.0.2 验证）：

1. **image 0 不是主程序**：探针输出
   `h0=0x107770000 magic=0xfeedfacf filetype=6 name0=/usr/lib/systemhook-D24E229DD48E6D14.dylib`；
   `h1=0x102d90000 filetype=2 name1=.../TeslaV4Unreal.app/TeslaV4Unreal`。
   1.0.1 的 `_dyld_get_image_header(0)` 检查失败 → 1.0.2 改为遍历找 `MH_EXECUTE`；
   设备日志确认 `matched Tesla 4.64.1 SecItem GOT layout` + 4 条 `keychain hook installed`。
2. **helper 写 App 包 EPERM**：仅 `platform-application + no-sandbox` 时，root helper
   `open(tmp, O_CREAT|O_EXCL)` 返回 `Operation not permitted`（uid=0 euid=0）；补
   `com.apple.private.security.storage.AppBundles` + `...AppDataContainers` 后原生 helper
   在 `dpkg -i` postinst 里直接 `patched OK`。
3. **注入链**：Tesla 在 RootHideConfig `appconfig` 里为 true（不注入），且不在
   `cn.zqbb.inject.plist` 可执行文件白名单（无 `TeslaV4Unreal`）。改 `TeslaApp=false` 并加
   `TeslaV4Unreal=true` 后（respring + 重启 App）tweak 注入成功。
4. **jbctl trustcache 路径**：`jbctl trustcache add /usr/libexec/...` 报 `passed macho path does not exist`；
   需传 `$(jbroot)/usr/libexec/...`（postinst 已改为用 `jbroot` 输出拼真实路径）。
5. **main.jsbundle 属主 `_installd`**：`access(main.jsbundle, W_OK)` 会 EPERM；改成实际在包目录
   建临时文件探写权限（也是最终会做的事）。

真机实测流程（`sudo dpkg -i` 输出）：

```
Setting up com.pandan.teslalivecam (1.0.2) ...
teslalivecam-patcher[...] found Tesla app: /var/containers/Bundle/Application/A57D.../TeslaV4Unreal.app
teslalivecam-patcher[...] main.jsbundle patched OK (Tesla 4.64.1, md5=1fa89dcdaba9ae7a9a5314240e841cbd)
found Tesla app: /var/containers/.../TeslaV4Unreal.app
main.jsbundle already patched: /var/containers/.../TeslaV4Unreal.app/main.jsbundle
found Tesla app: /rootfs/var/containers/.../TeslaV4Unreal.app
main.jsbundle already patched: /rootfs/var/containers/.../TeslaV4Unreal.app/main.jsbundle
```

- 卸载：`dpkg -r com.pandan.teslalivecam` → `main.jsbundle` md5 回到
  `d464fc0af01e259dd2db337d4087f4f5`，dylib/plist/patcher/script 被删。
- 重装：再次补丁到 `1fa89dcdaba9ae7a9a5314240e841cbd`，备份存在。
- 启动 Tesla（`uiopen -b com.teslamotors.TeslaApp`），App 容器
  `/var/mobile/Containers/Data/Application/FB80E960-420D-43C2-9DF8-0F9785544102/tmp/teslalivecam.log`：

```
loaded (bundle=com.teslamotors.TeslaApp)
matched Tesla 4.64.1 SecItem GOT layout
keychain hook installed: SecItemAdd (slot offset 0x3cde228)
keychain hook installed: SecItemCopyMatching (slot offset 0x3cde230)
keychain hook installed: SecItemDelete (slot offset 0x3cde238)
keychain hook installed: SecItemUpdate (slot offset 0x3cde240)
main.jsbundle already patched (Tesla 4.64.1): .../main.jsbundle
```

- `launchctl list` 中 `UIKitApplication:com.teslamotors.TeslaApp[...]` 存活，status 0；
  `/private/var/mobile/Library/Logs/CrashReporter/` 无新 Tesla crash。
- 未验证：UI 肉眼看首页「实时摄像头」行（需用户目视；插件侧日志/补丁/钩子全部就绪）。

---

## 7. 入口门控调整与 1.0.4 失败原因（本地验证，设备离线）

用户反馈：1.0.2 没开哨兵模式首页也常驻「实时摄像头」入口。

### 7.1 1.0.4 尝试（失败）

- 4.64.1 改为只替换 3 函数，`shouldShowVehicleCameraRow` 保留原厂，期望 `canUseCamera`（经 `isWebcamAvailable=true` 补丁）
  + `phoneKeyAuthorized` + Sentry/Dog 生效。
- 实际用户更新后「没出现实时摄像头」。反汇编 `VehicleCameraStaticProps`（#124093, 0x047EF620, 667B）发现：
  4.64.1 的 CN 分支 `r5 = !getIsCNUser(state)` 为 false 时 `JmpFalse` 直接跳到 0x1e4，
  再到 `JmpFalse` 0x225，**完全不调用 `isWebcamAvailable`**；`canUseCamera` 被写成 false。
  因此原厂 `shouldShowVehicleCameraRow` 在 CN 用户下永远返回 false，入口不可能出现。

### 7.2 1.0.5 最终改法（仅 4.64.1；4.63.5 保持上游 v5 4 函数版）

- 仍替换 3 函数：`capableShowingWebcam`（0x045BB97D, 101B）、`isWebcamAvailable`（0x03C4442B, 34B）、
  `canShowWebcam`（0x04DBAA08, 213B）。
- `shouldShowVehicleCameraRow`（#124090 @0x047EF5B9, 77B）保留主体，打 3 处 3 字节补丁：
  - `0x047EF5C2` (+0x09): `92 10 00` → `8e 10 00`（JmpFalse → Jmp +0x10 到 0x19，跳过 interior/selfie 检查）
  - `0x047EF5D8` (+0x1f): `92 09 00` → `90 03 00`（JmpFalse → JmpTrue +3 空跳，canUseCamera 门控失效）
  - `0x047EF5E1` (+0x28): `92 23 00` → `90 03 00`（JmpFalse → JmpTrue +3 空跳，phoneKeyAuthorized 门控失效）
- 补丁后 hermes-dec 反汇编确认：`Jmp` 到 0x19 → 读取 canUseCamera/phoneKey 后无条件空跳通过 → 只剩
  0x2b sentryModeEnabled / 0x36 supportsSentryCamWithDogMode / 0x3f dogModeEnabled 判断，
  等价于 `return sentryModeEnabled || (supportsSentryCamWithDogMode && dogModeEnabled)`。
- 5 处横幅 Jmp 不变；`jmpCount=8`；4.64.1 patched md5：**`de85f2c4c2e15f2379e985dfb90dc629`**。

### 7.3 本地验证（真实 4.64.1 bundle）

四种输入状态，原生 helper 与 bash 脚本都测（全部输出 md5 `de85f2c4c2e15f2379e985dfb90dc629`）：

| 输入 | 行为 |
|---|---|
| 原版 `d464fc0a...` | 正常打补丁 + 生成 `.orig` 备份 |
| 1.0.2 全解锁 `1fa89dcd...` + `.orig` 原版 | 识别 legacy，用 `.orig` 重打；`.orig` 仍为原版 md5 |
| 1.0.4 入口门控 `7a6ddc78...` | 识别 prevGated，在当前 bundle 上叠加 3 处小补丁（in-place），不覆盖 `.orig` |
| 已是 1.0.5 `de85f2c4...` | `already patched`，不改文件 |

另有 `TLLooksPatched` 校验 3 个函数头 + 8 处 jmp 新字节；若 1.0.2 的 legacy 包没有 `.orig` 备份或备份 md5 不对则跳过不改。

1.0.5 deb（`build.sh` + `pack-deb.py`）：
- `dist/com.pandan.teslalivecam_1.0.5_iphoneos-arm64e.deb` SHA256 `31e0708d9c81709549013c0c14a49fa02418faa27860a5010d380d2ea66a0d8c`
- `dist/com.pandan.teslalivecam_1.0.5_iphoneos-arm64.deb` SHA256 `55bcbc78914ba4b7dcb211e9942b3e38e9a86e82b15a8515246c13210e28c280`
- helper 四 entitlements（platform-application / no-sandbox / storage.AppBundles / storage.AppDataContainers）`machocheck` PASS；dylib fat arm64+arm64e PASS。

### 7.4 待真机确认

做完时 `.28` SSH 不可达（离线），设备上可能仍是 1.0.4 或 1.0.2，尚未安装 1.0.5。
上线后安装 1.0.5 应输出 `main.jsbundle patched OK (Tesla 4.64.1, md5=de85f2c4...)`（无论之前是 1.0.2 还是 1.0.4）；
然后确认：不开哨兵/宠物模式首页无「实时摄像头」入口；车机开哨兵模式后入口出现，点进去可看实时摄像头。
