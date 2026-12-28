# Tesla 实时摄像头 LiveCam（com.pandan.teslalivecam 1.0.1）

把上游 [981773252/tesla-root-ios-live-camera-ipa](https://github.com/981773252/tesla-root-ios-live-camera-ipa)
的「v5 补丁 IPA + 轻松签注入 TeslaKeychainFix.dylib」两步手工方案，做成一个越狱 deb：

| 上游做法 | 本 deb 做法 |
|---|---|
| 下载 649 MB 的 v5 补丁 IPA，用轻松签重签 | 直接装原版（或已重签的）Tesla 4.63.5，**不需要 v5 IPA** |
| ESign 签名时手工「添加注入」TeslaKeychainFix.dylib | TweakInject 按 `com.teslamotors.TeslaApp` 自动注入 `TeslaLiveCam.dylib` |
| 离线改 `main.jsbundle` | deb 安装时以 root 改 `main.jsbundle`（tweak 启动时也会兜底尝试） |
| 免费证书缺 `keychain-access-groups` 时删 `agrp` | 同样删 `agrp`，但**先查自身 entitlements**：已授权就不动，避免旧钥匙串数据切组 |

## 产物

| 文件 | 适用布局 |
|---|---|
| `dist/com.pandan.teslalivecam_1.0.1_iphoneos-arm64e.deb` | roothide / Relaxin：`/usr/lib/TweakInject/` + `/usr/libexec/`（`.28` 用这个） |
| `dist/com.pandan.teslalivecam_1.0.1_iphoneos-arm64.deb` | rootless：`/var/jb/usr/lib/TweakInject/` + `/var/jb/usr/libexec/` |

dylib 与 root 工具都是 **arm64 + arm64e 胖二进制**（Tesla 主程序本身是 thin arm64，iOS 17.0+）。

> **1.0.1（按历史插件踩坑复验后的加固）**
> - root 工具：保持 `platform-application` + `com.apple.private.security.no-sandbox` 双 entitlement（用真 `codesign` 签，非会丢 entitlement 的 ldid shim），放在 jbroot 内路径；
> - `postinst` 设置 `DISABLE_TWEAKS=1`，避免维护期被 ElleKit/roothide 注入；
> - bash 兜底脚本启动时主动把 `/var/jb/usr/bin`、`/usr/bin` 等加进 `PATH`（postinst 环境不一定带 coreutils 路径）；
> - 补丁扫描同时尝试宿主路径 `/var/containers/Bundle/Application` 与 RootHide/vroot 下指向真根的 `/rootfs/var/containers/Bundle/Application`，避免「jbroot 进程写宿主路径被重定向」的坑；postrm 同样双路径还原。

## 前提（缺一不可）

1. **Tesla App iOS 4.63.5 (4961)** 已安装，且 `main.jsbundle` 是原版或 v5 补丁版：
   - 原版：130,755,079 B，md5 `e57981d142202c119183483525663411`
   - v5：md5 `4306efc42e047554a87ccfbd95469e93`（检测到已打补丁会跳过）
   - 其它版本 / 其它 md5 一律跳过，不会改坏 App
2. **安装 deb 时 Tesla 已经装好**（postinst 才能扫描到并打补丁）。
   先装 deb 后装 Tesla 的话，装完 Tesla 再 `dpkg -i` 一次即可。
3. iPhone 系统 **iOS 17.0+**（Tesla 4.63.5 的 `MinimumOSVersion = 17.0`，`.20` 的 iOS 16.3.1 装不了）。
4. 越狱 TweakInject 正常（mobilesubstrate / ElleKit）。
   postinst 需要 `bash` + `coreutils`（`md5sum`、`sha1sum`、`dd`、`head`、`wc`、`tr`、`cp`、`mv`）；
   `.28` 上 coreutils 9.3 / bash 5.2 / gawk 已装。原生 root 工具能 exec 时会先用原生工具，否则自动走这个脚本兜底。
5. **车机侧已就绪**（与上游 README 第四章一致，否则「有入口没画面」）：
   `GUI_mobileCameraAccessEnabled=true`、`FEATURE_CamViewerServiceEnabled=true`、
   `VAPI_connectivityPackage=Premium`、`hermes-livestream` 在跑、开启哨兵模式和「通过手机应用程序查看摄像头」。

## 安装

```sh
cd plugins/tesla-livecam

# .28（iPhone 15 Pro / iOS 17.0 / Relaxin + roothide，/usr/lib/TweakInject）
scp dist/com.pandan.teslalivecam_1.0.1_iphoneos-arm64e.deb mobile@DEVICE_IP:/var/mobile/
ssh mobile@DEVICE_IP 'sudo dpkg -i /var/mobile/com.pandan.teslalivecam_1.0.1_iphoneos-arm64e.deb'

# 传统 rootless（/var/jb）
scp dist/com.pandan.teslalivecam_1.0.1_iphoneos-arm64.deb mobile@<ip>:/var/mobile/
ssh mobile@<ip> 'sudo dpkg -i /var/mobile/com.pandan.teslalivecam_1.0.1_iphoneos-arm64.deb'
```

装完建议 **respring 一次**（`sbreload`，或 Sileo 提示的 respring），并强杀已有的 Tesla 进程后冷启动
（TweakInject 对运行中的进程不会补注入；不需要重签，也不需要先卸旧 App）。

## 做了什么

### 1. `main.jsbundle` 门控补丁（对应上游 `tools/patch_ios_bundle.py`）

- 4 个门控函数整体替换为 `LoadConstTrue r0; Ret r0`（`78 00 5c 00` + 0x00 填充）：
  `capableShowingWebcam` `0x03B88A38`(101B)、`shouldShowVehicleCameraRow` `0x03D78936`(77B)、
  `isWebcamAvailable` `0x0322073D`(34B)、`canShowWebcam` `0x041DA581`(170B)
- 5 处横幅行 `JmpFalse` → `Jmp` + `Unreachable`：
  `0x03D2D581`、`0x03D2DCB2`、`0x03D2DCF4`、`0x03D2DD1E`、`0x03D2DD4D`
- 重算末尾 20 字节 `SHA1 = sha1(file[:-20])`，校验输出 md5 = v5 后原子替换原文件
- 首次打补丁前保留 `main.jsbundle.teslalivecam.orig`，卸载时 postrm 还原

写入者优先级：

1. `postinst` → `/usr/libexec/teslalivecam-patcher --patch-all`（ObjC 原生，带
   `platform-application` + `no-sandbox` entitlements；roothide 会先 `jbctl trustcache add`）
2. 若原生工具无法 exec（例如 Relaxin 上 trustcache 加不进去）→ 同一个 postinst 自动调用
   `bash /usr/libexec/teslalivecam-patch.sh`（只依赖系统已有的 bash + coreutils，不需要新二进制被信任）
3. 两者都失败时，`TeslaLiveCam.dylib` 在 App 启动时还会尝试一次；沙箱里通常对 App 包目录
   没有写权限，日志会明确提示需要以 root 重跑。

### 2. 钥匙串修复（对应上游 `TeslaKeychainFix.dylib`）

- 改写 Tesla 主程序 `__DATA_CONST,__got` 4 个槽位（相对 Mach-O 头）：
  `SecItemAdd 0x3b7a808`、`SecItemCopyMatching 0x3b7a810`、`SecItemDelete 0x3b7a818`、`SecItemUpdate 0x3b7a820`
- 每个槽位改写前用 `dlsym` 校验当前绑定值确实是对应 `SecItem*`，不匹配（非 4.63.5 二进制）就跳过
- 参数字典带 `kSecAttrAccessGroup` 时：用 `SecTaskCopyValueForEntitlement` 查自身
  `keychain-access-groups`；**已包含该组就原样放行**，没授权才删掉 `agrp` 回退默认组

### 3. 安装/卸载行为

- `postinst`：调用原生工具 + bash 兜底脚本，扫描 `/var/containers/Bundle/Application/*/Tesla*.app`
  及 `/rootfs/var/containers/Bundle/Application/*/Tesla*.app`（两边命中同一文件第二次会跳过）
- `postrm`：把 `main.jsbundle.teslalivecam.orig` 还原回 `main.jsbundle` 并删备份/临时文件

## 验证

安装输出里应出现其一：

```
main.jsbundle patched OK (md5=4306efc42e047554a87ccfbd95469e93): .../TeslaV4Unreal.app/main.jsbundle
# 或
main.jsbundle already patched: .../TeslaV4Unreal.app/main.jsbundle
```

设备上核对 bunde：

```sh
md5 /var/containers/Bundle/Application/*/Tesla*.app/main.jsbundle      # 4306efc42e047554a87ccfbd95469e93
ls -la /var/containers/Bundle/Application/*/Tesla*.app/main.jsbundle*
```

App 内日志（`NSLog` 同时写到 App 数据容器 `tmp/teslalivecam.log`）：

```sh
find /var/mobile/Containers/Data/Application -name teslalivecam.log
```

正常应看到：

```
[TeslaLiveCam] loaded (bundle=com.teslamotors.TeslaApp)
[TeslaLiveCam] keychain hook installed: SecItemAdd (slot offset 0x3b7a808)
[TeslaLiveCam] keychain hook installed: SecItemCopyMatching (slot offset 0x3b7a810)
[TeslaLiveCam] keychain hook installed: SecItemDelete (slot offset 0x3b7a818)
[TeslaLiveCam] keychain hook installed: SecItemUpdate (slot offset 0x3b7a820)
[TeslaLiveCam] main.jsbundle already patched: ...
```

若看到 `main.jsbundle not writable (...) need root patcher`，说明 postinst 时 Tesla 还没装或补丁没跑，重新
`sudo dpkg -i` 一次 deb，或 root shell 手动执行：

```sh
/usr/libexec/teslalivecam-patcher --patch-all
# 或
/usr/bin/bash /usr/libexec/teslalivecam-patch.sh
```

App 内预期：首页出现「实时摄像头 / 已启用哨兵模式」行；两个黄色感叹号消失；
「手机钥匙」出现「设置」；冷启动不用重登。

## 卸载 / 回滚

```sh
sudo dpkg -r com.pandan.teslalivecam
```

postrm 会自动把备份的原始 `main.jsbundle` 还原回去。若装之前就是上游 v5 IPA（没有备份），卸载只移除插件，不动 bundle。

## 限制与注意

- **只适配 Tesla 4.63.5 (4961)**。Tesla 更新后 bundle 大小/md5 对不上会直接跳过；不会套错偏移。
- **未在真机实测**（构建时两台设备均离线）。已完成：真机版 v5 IPA 的 bundle 全量比对、真机二进制
  `dyld_info -fixups` 槽位核对、合成 130 MB 文件的端到端补丁测试（原生工具 + bash 脚本）。
- 车机侧条件不满足时只能解锁入口，画面对不上属于车机/云端链路，不是本插件的问题。
- iOS 16 的 `.20` 设备无法安装 Tesla 4.63.5，不适用。
- 增加/升级 Tesla 后如果忘记重新 `dpkg -i`，tweak 日志会提示；按「验证」一节手动跑 root 工具即可。

## 构建

```sh
sh scripts/build.sh                                        # build/TeslaLiveCam.dylib + build/teslalivecam-patcher
python3 scripts/pack-deb.py roothide iphoneos-arm64e
python3 scripts/pack-deb.py rootless iphoneos-arm64
```

## 目录

```
src/TeslaLiveCam.m              钥匙串 GOT hook + 构造函数
src/TLBundlePatch.h/.m          main.jsbundle 补丁核心（dylib / root 工具共用）
src/TLLPatcher.m                root CLI：--patch-all / --patch <Tesla.app>
packaging/control               deb 元信息
packaging/TeslaLiveCam.plist    TweakInject filter（com.teslamotors.TeslaApp）
packaging/postinst, postrm      安装时打补丁 / 卸载时还原
packaging/teslalivecam-patch.sh bash + coreutils 兜底打补丁脚本
packaging/patcher.entitlements  原生 root 工具 entitlements
scripts/build.sh                clang 交叉编译 + ad-hoc 签名
scripts/pack-deb.py             ar + tar.gz 手工打包（不依赖 dpkg）
docs/EVIDENCE.md                离线验证记录
```
