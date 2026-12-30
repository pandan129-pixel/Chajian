# 交接：Tesla 实时摄像头 LiveCam（com.pandan.teslalivecam 1.0.4）

日期：2026-12-28（`.28` 真机验证于设备时间 2026-12-29 04:00）
项目：`plugins/tesla-livecam/`
来源：<https://github.com/981773252/tesla-root-ios-live-camera-ipa>（v5 方案，基准 Tesla 4.63.5）
目标：Tesla App（国区账号）：**4.63.5 (4961)** 与 **4.64.1 (5029)**（后者为 `.28` 实机版本）
产物：

| 文件 | 布局 | 状态 |
|---|---|---|
| `dist/com.pandan.teslalivecam_1.0.4_iphoneos-arm64e.deb` | roothide：`/usr/lib/TweakInject/` + `/usr/libexec/` | 1.0.4 本地验证；1.0.2 已 `.28` 真机验证 |
| `dist/com.pandan.teslalivecam_1.0.4_iphoneos-arm64.deb` | rootless：`/var/jb/usr/...` | 同源码构建，无对应设备实测 |

- 源地址：<https://pandan129-pixel.github.io/Chajian/>（发布后由 `repo/scripts/update.sh` 自动收 1.0.4）
- 1.0.4 产物 SHA256：
  - arm64e：`2437678119c956fcc12f7c21a0eb2b48f0a3a6d9fdd6e455f3c051cc0e0fbc62`
  - arm64：`3c4524210239ca868c6374d210cf76fb2face3492a5a92949468e6b0443eee20`
- 源码快照：`repo/sources/tesla-livecam/`

### 1.0.4 改动（按用户要求：入口只在哨兵/宠物模式开启时出现）

- 问题：1.0.2 沿用上游 4 函数恒真，`shouldShowVehicleCameraRow` 被替换为 true，导致**没开哨兵模式首页也常驻「实时摄像头」入口**；
  用户要求改回原厂入口门控。
- 改法（仅 4.64.1 表；4.63.5 保持上游 v5 完整 4 函数版，因无原版 bundle 无法重算部分补丁 md5）：
  - **不再替换 `shouldShowVehicleCameraRow`（0x047EF5B9, 77B）**，保留原判断：
    `supportsWebcamInteriorOnly/supportsSelfieCamera` → `canUseCamera` → `phoneKeyAuthorized` →
    `sentryModeEnabled || (supportsSentryCamWithDogMode && dogModeEnabled)`。
  - 仍替换 `capableShowingWebcam`、`isWebcamAvailable`（CN 解锁）与 `canShowWebcam`（预览页，进入后才生效）；
  - 5 处横幅 JmpFalse→Jmp 不变。
  - 新的 4.64.1 patched md5：**`7a6ddc783db892ed57c31a253f487d12`**（1.0.2 是 `1fa89dcd...`）。
  - `TLBundleVersion` 增加 `funcCount`（4.63.5=4，4.64.1=3）；`teslalivecam-patch.sh` 同步改成 4.64.1 只写 3 个函数 + 新 md5。
  - **1.0.2 → 1.0.4 升级兼容**：1.0.2 的 bundle md5 是 `1fa89dcd...`，`shouldShowVehicleCameraRow` 已被改成 true，
    不能当“已补丁”直接跳过。1.0.4 的 `TLLooksPatched` 额外检查该函数（guardedFuncOff）必须不是 `78 00 5c 00`；
    检测到 md5 == 旧版 `1fa89dcd...` 时，用同目录的 `.orig` 原版备份（校验 md5 == `d464fc0a...`）作为输入重新打
    3 函数补丁，成功后原子替换；bash 脚本同样处理（`legacy=1fa89dcd...` + 备份校验）。若备份缺失/损坏则跳过不改。
- 本地验证（真实 4.64.1 原版 bundle）：原生 helper 与 bash 脚本都产出 `7a6ddc78...`，SHA1 有效；
  断言 `shouldShowVehicleCameraRow` 区域逐字节未变，另外 3 函数为 `78 00 5c 00`+0，5 处 Jmp 正确。
- **未上机验证 1.0.4**：构建时 `.28` SSH 拒绝连接、设备离线；设备上当前仍是 1.0.2 已打补丁状态（md5 `1fa89dcd...`）。
  上线后需 `dpkg -i ...1.0.4...deb` 重装（会把 bundle 从 1.0.2 的 `1fa89dcd...` 重新打为 `7a6ddc78...`；已有 `.orig` 备份存在时自动复用），
  再验证：没开哨兵首页无入口；开哨兵（且手机钥匙已授权）后入口出现、可进实时摄像头。

## 0. 真机验证状态（`.28` iPhone 15 Pro / iOS 17.0 21A327 / Relaxin + roothide）

Tesla App 版本：**4.64.1 (5029)**，`com.teslamotors.TeslaApp`，app bundle：
`/var/containers/Bundle/Application/A57D0264-FC6D-4E62-9CB7-481796110DD4/TeslaV4Unreal.app`，
主程序 arm64，`main.jsbundle` 147,321,515 B，原版 md5 `d464fc0af01e259dd2db337d4087f4f5`。

已实测通过：

1. `sudo dpkg -i com.pandan.teslalivecam_1.0.4_iphoneos-arm64e.deb`：
   postinst 原生 `teslalivecam-patcher --patch-all` 成功：
   `main.jsbundle patched OK (Tesla 4.64.1, md5=1fa89dcdaba9ae7a9a5314240e841cbd)`；
   随后 bash 兜底脚本报告 `already patched`；磁盘 md5 变为 `1fa89dcd...`，生成
   `main.jsbundle.teslalivecam.orig`（147,321,515 B，md5 `d464fc0a...`）。
2. `sudo dpkg -r com.pandan.teslalivecam`：postrm 将 `main.jsbundle` 还原为 `d464fc0a...`，
   并删除 dylib/plist/patcher/patch.sh。
3. 再次 `dpkg -i`：重新补丁成功，回到 `1fa89dcd...`。
4. 冷启动 Tesla（`uiopen -b com.teslamotors.TeslaApp`），App 容器
   `FB80E960-420D-43C2-9DF8-0F9785544102/tmp/teslalivecam.log` 输出：
   ```
   loaded (bundle=com.teslamotors.TeslaApp)
   matched Tesla 4.64.1 SecItem GOT layout
   keychain hook installed: SecItemAdd (slot offset 0x3cde228)
   keychain hook installed: SecItemCopyMatching (slot offset 0x3cde230)
   keychain hook installed: SecItemDelete (slot offset 0x3cde238)
   keychain hook installed: SecItemUpdate (slot offset 0x3cde240)
   main.jsbundle already patched (Tesla 4.64.1): .../main.jsbundle
   ```
   Tesla 进程 `launchctl list` 中存活（status 0），无新的 crash 日志。
5. 尚未让用户肉眼确认 UI：需要手机上看首页是否出现「实时摄像头」行、两个黄色感叹号消失。
   车机侧本来已满足上游 README 第四章条件。

### 本机必须的环境配置（已改，重装 RootHide/相关插件可能被覆盖）

`.28` 上有 RootHide + zqbb 注入白名单；不改这两处 tweak 根本不会注入 Tesla（没有 teslalivecam.log）：

1. `/var/mobile/Library/RootHide/RootHideConfig.plist`（jbroot 内，即
   `/var/mobile/Containers/Shared/AppGroup/.jbroot-D24E229DD48E6D14/var/mobile/Library/RootHide/RootHideConfig.plist`）：
   `appconfig["com.teslamotors.TeslaApp"]` 由 `true` 改为 **`false`**。
2. `/var/mobile/Library/RootHide/cn.zqbb.inject.plist`：新增 **`TeslaV4Unreal = true`**
   （该文件是 zqbb 注入器按可执行文件名放行的白名单；原文件有 AMapiPhone/Runner/WhatsApp 等）。

改后 respring（`killall -9 SpringBoard`）再杀 Tesla 重开，tweak 即注入。备份在 `/tmp/RootHideConfig.plist.bak`、
`/tmp/zqbb_inject.plist.bak`（本机 Mac 临时目录）。

## 1. 现在是怎么做的（核心思路）

上游是「v5 补丁 IPA + ESign 注入 TeslaKeychainFix.dylib」两步；本 deb 变成「装原版 Tesla → 装 deb」：

- **bundle 补丁在 deb 安装阶段由 root 写入 App 包**，不在 App 沙箱内写：
  `postinst` → `teslalivecam-patcher --patch-all`（原生），失败则 `bash teslalivecam-patch.sh` 兜底。
  两者都内置 **4.63.5 / 4.64.1 双版本表**，按文件大小选版本，核对原版 md5、改完核对 patched md5 后
  同目录临时文件 + `rename` 原子替换；首次备份 `.teslalivecam.orig`，`postrm` 还原。
- **钥匙串修复**由 TweakInject 注入的 `TeslaLiveCam.dylib` 构造函数完成：
  找到主程序（遍历 `_dyld` 找 `MH_EXECUTE`，不假定 image 0）→ 按版本匹配 4 个 `SecItem*` GOT 槽位并
  逐槽用 `dlsym` 校验 → `vm_protect` 改写为 wrapper → 参数字典有 `agrp` 时先查自身
  `keychain-access-groups` entitlement，已授权不改、未授权才删 `agrp`。
- 不使用补丁 IPA、不依赖 ESign 注入；已装上游 v5 IPA 时检测到补丁 md5 会跳过 bundle 改写。

### 1.1 双版本补丁表

| | Tesla 4.63.5 (4961) | Tesla 4.64.1 (5029) |
|---|---|---|
| bundle size | 130,755,079 | 147,321,515 |
| 原版 md5 | `e57981d142202c119183483525663411` | `d464fc0af01e259dd2db337d4087f4f5` |
| 补丁后 md5 | `4306efc42e047554a87ccfbd95469e93`（4 函数） | `7a6ddc783db892ed57c31a253f487d12`（1.0.4 入口门控，3 函数） |
| capableShowingWebcam | `0x03B88A38` 101B | `0x045BB97D` 101B |
| shouldShowVehicleCameraRow | `0x03D78936` 77B（替换为 true） | `0x047EF5B9` 77B（**1.0.4 不替换，保留原哨兵门控**） |
| isWebcamAvailable | `0x0322073D` 34B | `0x03C4442B` 34B |
| canShowWebcam（预览页） | `0x041DA581` 170B | `0x04DBAA08` 213B |
| 5 处 JmpFalse→Jmp | 0x03D2D581 / 0x03D2DCB2 / 0x03D2DCF4 / 0x03D2DD1E / 0x03D2DD4D | 0x047A4A36 / 0x047A5185 / 0x047A51C7 / 0x047A51F1 / 0x047A5220 |
| GOT SecItemAdd/Copy/Delete/Update | 0x3b7a808/810/818/820 | 0x3cde228/230/238/240 |

4.64.1 细节：
- 有两个叫 `canShowWebcam` 的函数（#39101 216B 与 #159347 213B）；用 **#159347 @0x04DBAA08**
  （含 `showPrompts` / `hermesConnected` / 新增 `_isAppActive` 门控的 VehicleCamerasScreen 版本）。
- 1.0.2 的 4 函数全解锁 patched md5 为 `1fa89dcdaba9ae7a9a5314240e841cbd`（`.28` 真机实测过，已作废）；
  1.0.4 起 4.64.1 只改 3 个函数（见上），值 `7a6ddc783db892ed57c31a253f487d12`。
- 原厂 `shouldShowVehicleCameraRow` 反汇编（#124090）：`supportsWebcamInteriorOnly` 为真时要求 `supportsSelfieCamera`，
  然后要求 `canUseCamera && phoneKeyAuthorized && (sentryModeEnabled || (supportsSentryCamWithDogMode && dogModeEnabled))`。
  因此 1.0.4 若手机钥匙未授权，即使开哨兵入口也不会显示。
- `VehicleCTARow` #121794 @0x047A3667，7683B；5 个目标行索引变为 7/30/31/32/33。
  `VehicleChargingBalanceRow` 的 `JmpFalse` 原字节是 `92 71 46`（4.63.5 是 `92 71 40`，仅 Reg8 不同），
  其余 4 处旧字节与 4.63.5 相同。

### 1.2 postinst 执行顺序

1. `export DISABLE_TWEAKS=1`。
2. 找原生工具 `usr/libexec/teslalivecam-patcher`：用 `jbroot` 输出的真实 jbroot 路径尝试
   `jbctl trustcache add <realpath>`（传 vroot 路径会报 `passed macho path does not exist`），
   然后执行 `--patch-all`。
3. 无论原生工具结果如何，再找 `bash` 执行 `usr/libexec/teslalivecam-patch.sh` 兜底
   （脚本自带 PATH 补全，同样支持双版本）。
4. `postrm` 用 `/var/containers/...` 与 `/rootfs/...` 双路径把 `.orig` `cat` 回 `main.jsbundle`。

### 1.3 原生 helper 的 entitlements（关键坑）

只有 `platform-application + com.apple.private.security.no-sandbox` 时，`.28` 实测 uid=0 仍对
`/var/containers/Bundle/Application/.../TeslaV4Unreal.app` 建临时文件返回 `EPERM`
（读/枚举可以，写不行）。**必须**加：

```xml
<key>platform-application</key><true/>
<key>com.apple.private.security.no-sandbox</key><true/>
<key>com.apple.private.security.storage.AppBundles</key><true/>
<key>com.apple.private.security.storage.AppDataContainers</key><true/>
```

（参考 `rd-3x/BaseBin/jbctl/entitlements.plist`）。加上后原生 helper 从 postinst 直接补丁成功。

## 2. 本轮真机踩坑与修复（1.0.1 → 1.0.2）

1. **`_dyld_get_image_header(0)` 不是主程序**：RootHide/roothide 把
   `/usr/lib/systemhook-<jbrand>.dylib` 放在 image 0（filetype=6），主程序 `TeslaV4Unreal` 在 image 1（filetype=2）。
   1.0.1 的 `main header check failed` 导致钥匙串 hook 永不安装。
   → 改为遍历 `_dyld_image_count()` 找第一个 `MH_EXECUTE`。
2. **helper 缺 AppBundles 权限**：见 1.3，补丁写 App 包目录 EPERM → 补 `storage.AppBundles` +
   `storage.AppDataContainers` entitlements。
3. **Tesla 已更新到 4.64.1**：新 bundle/二进制偏移全变（见 1.1 表）→ 加 4.64.1 双版本支持
   （用 hermes-dec 反汇编定位函数与 `VehicleCTARow` 5 处 JmpFalse，`xcrun dyld_info -fixups` 定位 GOT）。
4. **jbctl trustcache 路径**：必须传 `$(jbroot)/usr/libexec/...` 真实路径，postinst 已按 `jbroot` 输出拼接。
5. **注入白名单/黑名单**（环境问题，非插件代码）：见「本机必须的环境配置」。
6. **JS bundle 文件属主是 `_installd`**：不要用 `access(main.jsbundle, W_OK)` 判断（会 EPERM），
   实际操作是建同目录临时文件 + rename；helper 里用 `open(tmp, O_CREAT|O_EXCL)` 实测写权限。

## 3. 文件清单

```
plugins/tesla-livecam/
├── README.md                       用法/支持版本/安装/验证/限制
├── HANDOFF.md                      本文件
├── src/
│   ├── TeslaLiveCam.m              dylib：主程序定位 + 双版本 4×SecItem GOT hook + entitlement 判断 + 构造
│   ├── TLBundlePatch.h/.m          bundle 双版本补丁核心（dylib 与 CLI 共用）
│   └── TLLPatcher.m                CLI：--patch-all | --patch <Tesla.app>
├── packaging/
│   ├── control                     com.pandan.teslalivecam 1.0.4，Depends firmware>=17.0, mobilesubstrate
│   ├── TeslaLiveCam.plist          filter：com.teslamotors.TeslaApp
│   ├── postinst / postrm           安装打补丁 / 卸载还原
│   ├── teslalivecam-patch.sh       bash + coreutils 兜底脚本（双版本）
│   └── patcher.entitlements        helper 的 4 个 entitlements
├── scripts/build.sh, pack-deb.py
├── docs/EVIDENCE.md                离线 + .28 真机证据
├── build/ dist/
```

## 4. 构建与发布

```sh
cd ~/Desktop/iphone/plugins/tesla-livecam
sh scripts/build.sh
python3 scripts/pack-deb.py roothide iphoneos-arm64e
python3 scripts/pack-deb.py rootless iphoneos-arm64

cd ~/Desktop/iphone/repo
sh scripts/update.sh          # 汇总 dist 最新版（会清掉 1.0.0/1.0.1）、同步 sources、commit + push
```

## 5. 剩余待确认 / 后续

1. **UI 肉眼确认**：在 `.28` 手机上打开 Tesla，看首页是否出现「实时摄像头」行、两个黄色感叹号是否消失；
   `.28` 的 `teslalivecam.log` 与进程状态已确认注入/补丁/钩子全部成功。
2. 车机侧若未满足条件，点进实时摄像头仍可能没画面（与上游 README 第四章一致）。
3. 若 Tesla 再升级：按 `hermes-dec`（`HBCReader` + `parse_hbc_bytecode`）找 4 个函数与
   `VehicleCTARow` 的 5 个 `JmpFalse`（改 `Jmp` 保留 Addr8 + Unreachable），
   用 `xcrun dyld_info -fixups <TeslaV4Unreal> | grep SecItem` 找 4 个 GOT 槽位，
   新版本常量加进 `kVersions[]`（`TLBundlePatch.m`）、`kGotLayouts[]`（`TeslaLiveCam.m`）、
   `teslalivecam-patch.sh` 的 case，并重新计算 patched md5。
   Hermes 定位代码参考临时脚本：
   `/tmp/find_funcs_4641.py`、`/tmp/dis_4641.py`（hermes-dec 源码在 opencode 临时目录 `hermes-dec/`）。
