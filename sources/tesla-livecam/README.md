# Tesla 实时摄像头 LiveCam（com.pandan.teslalivecam 1.0.5）

把上游 [981773252/tesla-root-ios-live-camera-ipa](https://github.com/981773252/tesla-root-ios-live-camera-ipa)
的「v5 补丁 IPA + 轻松签注入 TeslaKeychainFix.dylib」两步手工方案，做成一个越狱 deb；
除上游基准 **Tesla 4.63.5 (4961)** 外，已适配并在真机实测 **Tesla 4.64.1 (5029)**。

| 上游做法 | 本 deb 做法 |
|---|---|
| 下载 649 MB 的 v5 补丁 IPA，用轻松签重签 | 直接装原版 Tesla，**不需要补丁 IPA** |
| ESign 签名时手工「添加注入」TeslaKeychainFix.dylib | TweakInject 按 `com.teslamotors.TeslaApp` 自动注入 `TeslaLiveCam.dylib` |
| 离线改 `main.jsbundle` | deb 安装时以 root 改 `main.jsbundle`（tweak 启动时也会兜底尝试） |
| 免费证书缺 `keychain-access-groups` 时删 `agrp` | 同样删 `agrp`，但**先查自身 entitlements**：已授权就不动，避免旧钥匙串数据切组 |

## 产物

| 文件 | 适用布局 |
|---|---|
| `dist/com.pandan.teslalivecam_1.0.5_iphoneos-arm64e.deb` | roothide / Relaxin：`/usr/lib/TweakInject/` + `/usr/libexec/`（`.28` 用这个；1.0.2 已实测，1.0.5 待真机装/看 UI） |
| `dist/com.pandan.teslalivecam_1.0.5_iphoneos-arm64.deb` | rootless：`/var/jb/usr/lib/TweakInject/` + `/var/jb/usr/libexec/` |

dylib 与 root 工具都是 **arm64 + arm64e 胖二进制**（Tesla 主程序本身是 thin arm64，iOS 17.0+）。

## 支持的 Tesla 版本

| Tesla | build | main.jsbundle 大小 | 原版 md5 | 补丁后 md5 |
|---|---|---|---|---|
| 4.63.5 | 4961 | 130,755,079 | `e57981d142202c119183483525663411` | `4306efc42e047554a87ccfbd95469e93` |
| 4.64.1 | 5029 | 147,321,515 | `d464fc0af01e259dd2db337d4087f4f5` | `de85f2c4c2e15f2379e985dfb90dc629`（1.0.5 入口门控版） |

其它版本 / md5 不匹配时一律跳过，不会改坏 App。

> **1.0.5 行为变更（4.64.1）**：`shouldShowVehicleCameraRow` 保留主体，但额外打 3 处小补丁：
> 绕过 `supportsWebcamInteriorOnly/supportsSelfieCamera`、`canUseCamera`、`phoneKeyAuthorized` 三个前置门控，
> 只保留最后的 `sentryModeEnabled || (supportsSentryCamWithDogMode && dogModeEnabled)`。
> 所以**入口只在哨兵模式或（车辆支持且开启）宠物模式时出现**，不再依赖手机钥匙，也不再首页常驻。
> （1.0.4 曾尝试保留原厂全部前置门控，但 4.64.1 的 `VehicleCameraStaticProps` 在 CN 分支里 `canUseCamera` 恒 false、
> 不调用 `isWebcamAvailable`，导致入口永远不出现，故有 1.0.5。）
> `capableShowingWebcam`、`isWebcamAvailable`、`canShowWebcam` 仍保持解锁（CN 门控 / 预览页门控不变）。
> 4.63.5 仍保持上游 v5 的完整 4 函数版本（`4306efc4...`）。
> 1.0.5 仅完成本地真实 4.64.1 bundle 验证（含 1.0.2/1.0.4 升级路径），尚未上机安装（`.28` 离线）。

## 前提（缺一不可）

1. **Tesla App 4.63.5 或 4.64.1** 已安装。
2. **安装 deb 时 Tesla 已经装好**（postinst 才能扫描到并打补丁）。
   先装 deb 后装 Tesla 的话，装完 Tesla 再 `dpkg -i` 一次即可。
3. iPhone 系统 **iOS 17.0+**（Tesla 4.63.5/4.64.1 的 `MinimumOSVersion = 17.0`，`.20` 的 iOS 16.3.1 装不了）。
4. 越狱 TweakInject 正常（mobilesubstrate / ElleKit）。
   postinst 优先用原生 root 工具，失败则自动走 `bash + coreutils` 兜底脚本。
5. **车机侧已就绪**（与上游 README 第四章一致，否则「有入口没画面」）：
   `GUI_mobileCameraAccessEnabled=true`、`FEATURE_CamViewerServiceEnabled=true`、
   `VAPI_connectivityPackage=Premium`、`hermes-livestream` 在跑、开启哨兵模式和「通过手机应用程序查看摄像头」。

### RootHide / 注入白名单环境（`.28` 实测必须）

某些 RootHide 环境（如本机 `.28` 的 Relaxin + roothide + zqbb 注入白名单）默认不让 tweak 注入 Tesla，
装完 deb 后 App 里不会有 `teslalivecam.log`。需要两处配置：

1. **RootHide 黑名单**：`/var/mobile/Library/RootHide/RootHideConfig.plist` 的
   `appconfig["com.teslamotors.TeslaApp"]` 改为 `false`（本来是 `true` 时完全不注入）。
2. **可执行文件注入白名单**：若存在 `/var/mobile/Library/RootHide/cn.zqbb.inject.plist`，
   添加 `<key>TeslaV4Unreal</key><true/>`（该设备上 `AMapiPhone` / `Runner` / `WhatsApp` 等都在这张表里）。
3. 改完 respring（`sbreload` 或 `killall -9 SpringBoard`），强杀并重开 Tesla。

本机 `.28` 已按上述修改并验证；之后若重装 RootHide/相关插件被覆盖，需要重新设置。

## 安装

```sh
cd plugins/tesla-livecam

# .28（iPhone 15 Pro / iOS 17.0 / Relaxin + roothide，/usr/lib/TweakInject）
scp dist/com.pandan.teslalivecam_1.0.5_iphoneos-arm64e.deb mobile@DEVICE_IP:/var/mobile/
ssh mobile@DEVICE_IP 'sudo dpkg -i /var/mobile/com.pandan.teslalivecam_1.0.5_iphoneos-arm64e.deb'

# 传统 rootless（/var/jb）
scp dist/com.pandan.teslalivecam_1.0.5_iphoneos-arm64.deb mobile@<ip>:/var/mobile/
ssh mobile@<ip> 'sudo dpkg -i /var/mobile/com.pandan.teslalivecam_1.0.5_iphoneos-arm64.deb'
```

装完建议 **respring 一次**，并强杀已有的 Tesla 进程后冷启动
（TweakInject 对运行中的进程不会补注入；不需要重签，也不需要先卸旧 App）。

## 做了什么

### 1. `main.jsbundle` 门控补丁

- 4 个门控函数整体替换为 `LoadConstTrue r0; Ret r0`（`78 00 5c 00` + 0x00 填充）：
  - 4.63.5：`capableShowingWebcam 0x03B88A38`(101B)、`shouldShowVehicleCameraRow 0x03D78936`(77B)、
    `isWebcamAvailable 0x0322073D`(34B)、`canShowWebcam 0x041DA581`(170B)
  - 4.64.1（1.0.5 起）：`capableShowingWebcam 0x045BB97D`(101B)、`isWebcamAvailable 0x03C4442B`(34B)、
    `canShowWebcam 0x04DBAA08`(213B，新增 `_isAppActive` 检查，跳过整个函数)；
    `shouldShowVehicleCameraRow 0x047EF5B9`(77B) 保留主体，打 3 处 3 字节小补丁只留哨兵/宠物判断：
    `0x047EF5C2` `92 10 00→8E 10 00`（跳过 interior/selfie）、
    `0x047EF5D8` `92 09 00→90 03 00`（空跳，绕过 canUseCamera）、
    `0x047EF5E1` `92 23 00→90 03 00`（空跳，绕过 phoneKeyAuthorized）
- 5 处横幅行 `JmpFalse` → `Jmp` + `Unreachable`（4.64.1 的 `VehicleChargingBalanceRow` 原字节变为 `92 71 46`）
- 升级兼容：1.0.2 全解锁包 `1fa89dcd...` 会用 `.orig` 原版备份重打；1.0.4 门控包 `7a6ddc78...` 直接在当前 bundle 上叠加 3 处小补丁
- 重算末尾 20 字节 `SHA1 = sha1(file[:-20])`，校验输出 md5 后再原子替换原文件
- 首次打补丁前保留 `main.jsbundle.teslalivecam.orig`，卸载时 postrm 还原

写入者优先级：

1. `postinst` → `/usr/libexec/teslalivecam-patcher --patch-all`（ObjC 原生，带
   `platform-application` + `no-sandbox` + `storage.AppBundles` + `storage.AppDataContainers` 四个 entitlements；
   roothide 会用 `jbroot` 真实路径尝试 `jbctl trustcache add`）
2. 若原生工具失败/无法 exec → 同一个 postinst 自动调用
   `bash /usr/libexec/teslalivecam-patch.sh`（bash + coreutils 兜底，同时支持 4.63.5 / 4.64.1）
3. 两者都失败时，`TeslaLiveCam.dylib` 在 App 启动时还会尝试一次（沙箱里一般会被拒绝）

### 2. 钥匙串修复

- 定位主程序时遍历 `_dyld` image list 找 `MH_EXECUTE`，**不假设 image 0 是主程序**
  （RootHide/roothide 会把 `systemhook-*.dylib` 放在 image 0）
- 按版本匹配 GOT 槽位并逐槽用 `dlsym` 校验绑定值：
  - 4.63.5：`SecItemAdd 0x3b7a808`、`CopyMatching 0x3b7a810`、`Delete 0x3b7a818`、`Update 0x3b7a820`
  - 4.64.1：`SecItemAdd 0x3cde228`、`CopyMatching 0x3cde230`、`Delete 0x3cde238`、`Update 0x3cde240`
- 参数字典带 `kSecAttrAccessGroup` 时：用 `SecTaskCopyValueForEntitlement` 查自身
  `keychain-access-groups`；**已包含该组就原样放行**，没授权才删掉 `agrp` 回退默认组

### 3. 安装/卸载行为

- `postinst`：扫描 `/var/containers/Bundle/Application/*/Tesla*.app` 及
  `/rootfs/var/containers/Bundle/Application/*/Tesla*.app`（同一文件第二次自动跳过）
- `postrm`：把 `main.jsbundle.teslalivecam.orig` 还原回 `main.jsbundle` 并删备份/临时文件

## 验证

安装输出应出现：

```
main.jsbundle patched OK (Tesla 4.64.1, md5=de85f2c4c2e15f2379e985dfb90dc629): .../TeslaV4Unreal.app/main.jsbundle
# 或
main.jsbundle already patched (Tesla 4.64.1): .../TeslaV4Unreal.app/main.jsbundle
```

设备上核对：

```sh
md5sum /var/containers/Bundle/Application/*/Tesla*.app/main.jsbundle   # 4.64.1 期望 de85f2c4...
ls -la /var/containers/Bundle/Application/*/Tesla*.app/main.jsbundle*
find /var/mobile/Containers/Data/Application -name teslalivecam.log
```

App 内日志正常应看到（1.0.2 在 `.28` 真机已验证；1.0.5 仅换了入口门控，日志格式相同）：

```
loaded (bundle=com.teslamotors.TeslaApp)
matched Tesla 4.64.1 SecItem GOT layout
keychain hook installed: SecItemAdd (slot offset 0x3cde228)
keychain hook installed: SecItemCopyMatching (slot offset 0x3cde230)
keychain hook installed: SecItemDelete (slot offset 0x3cde238)
keychain hook installed: SecItemUpdate (slot offset 0x3cde240)
main.jsbundle already patched (Tesla 4.64.1): .../main.jsbundle
```

App 内预期：
- 未开哨兵/宠物模式：首页**不显示**「实时摄像头」入口；
- 开启哨兵模式（或支持的宠物模式）后：首页出现「实时摄像头 / 已启用哨兵模式」行，可进入实时摄像头；
- 两个黄色感叹号消失；「手机钥匙」出现「设置」；冷启动不用重登。

## 卸载 / 回滚

```sh
sudo dpkg -r com.pandan.teslalivecam
```

postrm 会把备份的原始 `main.jsbundle` 还原回去（`.28` 实测卸载后 md5 回到 `d464fc0a...`）。
若装之前就是上游 v5 IPA（没有备份），卸载只移除插件，不动 bundle。

## 限制与注意

- 仅支持 **Tesla 4.63.5 (4961) / 4.64.1 (5029)**；更新后需重新定位偏移。
- 4.64.1 的 1.0.5 入口只由哨兵模式 / 宠物模式决定（已绕过 canUseCamera、phoneKeyAuthorized 与 interior/selfie 检查）。
- 车机侧条件不满足时只能解锁入口，画面属于车机/云端链路，不是本插件的问题。
- iOS 16 的 `.20` 设备无法安装 Tesla 4.63.5+，不适用。
- RootHide / zqbb 注入白名单环境需按上文修改配置，否则 tweak 不会注入 Tesla。

## 构建

```sh
sh scripts/build.sh                                        # build/TeslaLiveCam.dylib + build/teslalivecam-patcher
python3 scripts/pack-deb.py roothide iphoneos-arm64e
python3 scripts/pack-deb.py rootless iphoneos-arm64
```

## 目录

```
src/TeslaLiveCam.m              钥匙串 GOT hook（双版本槽位 + 主程序定位）+ 构造函数
src/TLBundlePatch.h/.m          main.jsbundle 补丁核心（4.63.5 / 4.64.1 双版本表）
src/TLLPatcher.m                root CLI：--patch-all / --patch <Tesla.app>
packaging/control               deb 元信息（1.0.5）
packaging/TeslaLiveCam.plist    TweakInject filter（com.teslamotors.TeslaApp）
packaging/postinst, postrm      安装时打补丁 / 卸载时还原
packaging/teslalivecam-patch.sh bash + coreutils 兜底打补丁脚本（双版本）
packaging/patcher.entitlements  原生 root 工具 entitlements（含 AppBundles/AppDataContainers）
scripts/build.sh                clang 交叉编译 + ad-hoc 签名
scripts/pack-deb.py             ar + tar.gz 手工打包
docs/EVIDENCE.md                离线 + .28 真机验证记录
HANDOFF.md                      交接文档
```
