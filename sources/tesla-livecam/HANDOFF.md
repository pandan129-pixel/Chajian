# 交接：Tesla 实时摄像头 LiveCam（com.pandan.teslalivecam 1.0.1）

日期：2026-12-28
项目：`plugins/tesla-livecam/`
来源：<https://github.com/981773252/tesla-root-ios-live-camera-ipa>（v5 方案）
目标：Tesla App iOS **4.63.5 (4961)**，bundle id `com.teslamotors.TeslaApp`，国区账号
产物：

| 文件 | 布局 | 状态 |
|---|---|---|
| `dist/com.pandan.teslalivecam_1.0.1_iphoneos-arm64e.deb` | roothide：`/usr/lib/TweakInject/` + `/usr/libexec/` | 已推源 |
| `dist/com.pandan.teslalivecam_1.0.1_iphoneos-arm64.deb` | rootless：`/var/jb/usr/...` | 已推源 |

已发布到 Pandan 源自建仓库（`repo/`）：
- 首版 `1.0.0` 提交 `c28722c update repo: 2026-12-28 11:15`；复验后加固版 **`1.0.1`** 已重新打包推源（提交见 `repo` `git log`）。
- 源地址：<https://pandan129-pixel.github.io/Chajian/>
- 源内文件：
  - `docs/debs/com.pandan.teslalivecam_1.0.1_iphoneos-arm64e.deb`（SHA256 `fd4aba0c8bc761a087a43455b516ca5ac9cfe65945beb1d160bf486e9ba84164`）
  - `docs/debs/com.pandan.teslalivecam_1.0.1_iphoneos-arm64.deb`（SHA256 `81fbacd1b4a51479385586bd6b035b18be92191eb15267b814bef910566a9f58`）
- 源码快照：`repo/sources/tesla-livecam/`（含本 HANDOFF.md）
- 注意：1.0.0 那次 `scripts/update.sh` 按默认扫描规则把 **watrans 0.6.0 → 0.8.2** 也推上去了，如不需要需手动回退。

**当前状态：代码 / 构建 / 推送完成，尚未真机实测**（12-28 构建时 `.20`、`.28` 都 SSH 不可达）。
`.20` 是 iOS 16.3.1，装不了 Tesla 4.63.5（MinimumOSVersion=17.0）；真机验证只能在 `.28`
（iPhone 15 Pro / iOS 17.0 / Relaxin + roothide）上做。

### 1.0.1 复验加固（对照历史插件踩坑记录）

复验参考了 `jbb/docs/S19`（root 工具 entitlements / trustcache / jbroot 写宿主路径）、
`jbb/docs/ref/apelin-tweak-rules-handoff`（R1–R17）、`xianyu-duo` 真机崩溃记录、
`amap-splash` 架构与 `repo/` 发布规则，逐项核对后修了这些：

1. **root 工具权限**（之前已做，复验确认）：必须放在 jbroot 内 + 用真 `codesign --entitlements`
   签 `platform-application` + `com.apple.private.security.no-sandbox`（**不能**用会丢 entitlement 的
   `.buildtools/ldid` shim）；`machocheck --require-entitlement` 回读 XML/DER 均通过。
   仅 `ldid` 签或没签 entitlement 时 root 进程也会被沙盒拦住，对
   `/var/containers/Bundle/Application` 的 opendir 直接 `EPERM`。
2. **特权维护进程防注入**：`postinst` 里 `export DISABLE_TWEAKS=1`，避免调用 helper/脚本时被
   ElleKit/roothide systemhook 注入。
3. **postinst PATH**：`bash` 兜底脚本开头把 `/var/jb/usr/bin`、`/var/jb/bin`、`/usr/bin`、`/bin`、
   `/rootfs/var/jb/usr/bin` 追加进 `PATH`，避免 dpkg 环境找不到 coreutils（`md5sum`/`sha1sum`/`dd` 等）
   直接 "missing tool" 退出。
4. **jbroot/宿主路径**：按 `S19 §5.5`（jbroot 进程写宿主路径可能被 RootHide vroot 重定向）与
   R11（bootstrap shell `/` 是 jbroot、真根在 `/rootfs`），补丁扫描/还原同时尝试
   `/var/containers/Bundle/Application` 与 `/rootfs/var/containers/Bundle/Application`，
   重复命中同一文件时第二次按已补丁 md5 自动跳过。
5. 复验通过项（详见 `docs/EVIDENCE.md` §5）：常量与上游/真 bundle 一致、真实 Tesla 二进制
   GOT 槽位一致、`machocheck` 双架构 + filter + entitlement、`clang --analyze` 无告警、
   合成 130MB 文件原生/ bash 双路径逐字节一致、幂等、错误 md5 不动文件、备份还原正确。

---

## 1. 现在是怎么做的（核心思路）

上游原方案要两步手工操作：

1. 安装 649 MB 的 v5 补丁 IPA（在电脑上把 `main.jsbundle` 的 4 个函数改成恒 true、5 处
   `JmpFalse → Jmp`，并重算末尾 20 字节 SHA1）；
2. ESign 重签时手工注入 `TeslaKeychainFix.dylib`，hook `SecItem*` 删掉 `kSecAttrAccessGroup`。

本项目的 deb 把它变成「装原版 Tesla 4.63.5 → 装 deb」：

- **bundle 补丁由 root 在 deb 安装阶段写到 App 包里的 `main.jsbundle`**，不是运行时在
  App 进程里写。原因：App 沙箱通常不允许写自己的 `.app` 目录；而且 upstream 的 v5 IPA
  本来就是直接改磁盘上的 bundle。deb 的 `postinst` 以 root 身份扫描
  `/var/containers/Bundle/Application/*/Tesla*.app` 并打补丁。
- **钥匙串修复由注入的 `TeslaLiveCam.dylib` 在 App 启动构造函数里完成**（上游
  `TeslaKeychainFix.dylib` 的等价实现，并加了权限判断，见下）。
- **不替换 IPA、不依赖 ESign 注入**。用户如果之前已经装了上游 v5 IPA，bundle 已是补丁版
  md5（`4306efc4…`），postinst 会识别并跳过 bundle 改写，dylib 照样完成钥匙串修复。

### 1.1 安装期打 bundle 补丁（postinst → 两条路径）

`packaging/postinst`（root）执行顺序：

1. `export DISABLE_TWEAKS=1`（维护期不接收 tweak 注入）。
2. 找原生 root 工具 `usr/libexec/teslalivecam-patcher`（roothide 下先尝试
   `jbctl trustcache add` 给 ad-hoc 二进制加信任；候选路径含 `/var/jb/basebin/jbctl`、`/basebin/jbctl`、
   `/rootfs/var/jb/basebin/jbctl`），执行 `--patch-all`。
3. **无论原生工具是否成功**，再找 `bash` 执行 `usr/libexec/teslalivecam-patch.sh` 兜底。
   兜底脚本只依赖系统已有的 `bash + coreutils`（`md5sum`/`sha1sum`/`dd`/`head`/`wc`/`tr`/`cp`/`mv`），
   不需要新二进制被 trustcache 信任；脚本会先把 jbroot/rootfs 的 bin 目录补进 `PATH`。
   Relaxin/roothide 上 `trustcache add` 可能无效，这条是保险。
4. 两条路径的逻辑完全一致（同一套偏移/字节/校验），只是实现语言不同：
   - 扫描 `/var/containers/Bundle/Application/*/Tesla*.app` 与
     `/rootfs/var/containers/Bundle/Application/*/Tesla*.app`（同一文件二次命中会跳过）；
   - 对每个 `Tesla*.app/main.jsbundle`：先核对 size == `130755079`；
   - 快检补丁位（4 个函数头 + 5 处新跳转字节）——已补丁直接跳过；
   - `access(path, W_OK)` 写权限探测（App 进程里调用时省掉 130 MB 哈希）；
   - `md5sum == e57981d142202c119183483525663411`（原版）才继续，否则跳过；
     同时逐处校对 5 处 `JmpFalse` 旧字节；
   - 首次打补丁前复制 `main.jsbundle.teslalivecam.orig` 备份；
   - 复制到 `main.jsbundle.teslalivecam.tmp`，写入所有补丁，重算末尾 20 字节
     `SHA1 = sha1(file[:-20])`；
   - 核对 tmp 的 md5 == `4306efc42e047554a87ccfbd95469e93`（上游 v5 成品 md5）；
   - `fsync` + `rename` 原子替换原 `main.jsbundle`；失败则删 tmp、保留原文件。

原生工具路径正常时最稳；bash 路径是 12-28 追加的，专门解决 `.28` 上 trustcache 可能
不可用导致新二进制无法 exec 的问题。

### 1.2 运行期钥匙串修复（`TeslaLiveCam.dylib`）

由 TweakInject filter（`com.teslamotors.TeslaApp`）注入。构造函数里：

1. 日志：`NSLog` 同时写 App 数据容器 `tmp/teslalivecam.log`；
2. 钥匙串 GOT hook：
   - Tesla 是 arm64 thin 二进制，使用 dyld chained fixups；4 个 `SecItem*` 槽位在
     `__DATA_CONST,__got`（相对 Mach-O 头）：
     `SecItemAdd 0x3b7a808`、`SecItemCopyMatching 0x3b7a810`、
     `SecItemDelete 0x3b7a818`、`SecItemUpdate 0x3b7a820`
   - 改写前用 `dlsym(RTLD_DEFAULT, "SecItemXxx")` 校验槽位当前指针确实是该符号
     （用 `ptrauth_strip` 后比较）；不匹配（不是 4.63.5 二进制）就跳过，不乱写；
   - `vm_protect(..., VM_PROT_READ|VM_PROT_WRITE|VM_PROT_COPY)` 后写入自己的 hook 函数；
   - 4 个 wrapper：如果参数字典里有 `kSecAttrAccessGroup`（`agrp`），先调用
     `SecTaskCreateFromSelf` + `SecTaskCopyValueForEntitlement(keychain-access-groups)`
     检查当前 App 签名 entitlement 是否本来就包含这个组：
     - 包含 → **原样放行**（TrollStore / 保留原权限的安装方式，旧钥匙串数据继续可用）；
     - 不包含 / 查询失败 → 浅拷贝参数字典并删掉 `agrp` 键，回退默认钥匙串组（免费证书缺权限场景）。
3. 如果当前 bundle 还没被 postinst 打过补丁，构造函数还会调用 `TLPatchBundleAtPath` 尝试一次
   （沙箱里通常 `access(W_OK)` 就失败，只会在日志里提示需要 root 打补丁）。

### 1.3 卸载

`packaging/postrm`：扫描 `/var/containers/Bundle/Application/*/Tesla*.app`，若存在
`main.jsbundle.teslalivecam.orig` 就 `cat` 回去并删备份、删 `.tmp`。若装之前就是 v5 IPA
（无备份），卸载只删插件，不改 bundle。

---

## 2. 关键常量（Tesla 4.63.5 / Hermes v96）

```
main.jsbundle size          130755079
原版 md5                    e57981d142202c119183483525663411
v5 成品 md5                 4306efc42e047554a87ccfbd95469e93
Hermes 尾部校验             file[-20:] = sha1(file[:-20])

4 个函数替换为 78 00 5c 00 + 0x00 填充（LoadConstTrue r0; Ret r0）：
  capableShowingWebcam          0x03B88A38  101 B
  shouldShowVehicleCameraRow    0x03D78936   77 B
  isWebcamAvailable             0x0322073D   34 B
  canShowWebcam (预览页)         0x041DA581  170 B

5 处横幅 JmpFalse -> Jmp + Unreachable：
  0x03D2D581  92 71 40 -> 8e 71 00  (VehicleChargingBalanceRow)
  0x03D2DCB2  92 3c 18 -> 8e 3c 00  (DismissableSecureYourAccountPromptRow)
  0x03D2DCF4  92 24 16 -> 8e 24 00  (FinancingOverduePayment)
  0x03D2DD1E  92 29 15 -> 8e 29 00  (FinancingLeaseReturnBanner)
  0x03D2DD4D  92 24 11 -> 8e 24 00  (FinancingIDVerificationBanner)

钥匙串 GOT 槽位（相对 Mach-O 头；真机二进制绝对地址 0x103B7A8xx）：
  SecItemAdd 0x3b7a808 / SecItemCopyMatching 0x3b7a810
  SecItemDelete 0x3b7a818 / SecItemUpdate 0x3b7a820
```

`TLBundlePatch.m` 用到的常量已在本地与上游 `patch_ios_bundle.py` / `docs/technical.md`
逐项断言一致；GOT 槽位用下载的 v5 IPA 里真实 `TeslaV4Unreal` 二进制
`xcrun dyld_info -fixups` 核对过。

---

## 3. 文件清单

```
plugins/tesla-livecam/
├── README.md                       用法/原理/安装/限制（面向使用者）
├── HANDOFF.md                      本文件
├── src/
│   ├── TeslaLiveCam.m              dylib：钥匙串 GOT hook + 构造函数 + runtime 补丁尝试
│   ├── TLBundlePatch.h/.m          main.jsbundle 补丁核心（dylib 与 root CLI 共用）
│   └── TLLPatcher.m                root CLI：--patch-all | --patch <Tesla.app>
├── packaging/
│   ├── control                     Package: com.pandan.teslalivecam，Version 1.0.1，Depends firmware>=17.0, mobilesubstrate
│   ├── TeslaLiveCam.plist          TweakInject filter：com.teslamotors.TeslaApp
│   ├── postinst / postrm           安装打补丁（原生 + bash 兜底）/ 卸载还原备份
│   ├── teslalivecam-patch.sh       bash + coreutils 兜底补丁脚本
│   └── patcher.entitlements        原生 root 工具签名用：platform-application + no-sandbox
├── scripts/
│   ├── build.sh                    交叉编译 fat arm64+arm64e 并 ad-hoc 签名
│   └── pack-deb.py                 ar + tar.gz 手工打包（不依赖 dpkg）
├── docs/EVIDENCE.md                离线验证记录（真数据、fixups、合成端到端测试）
├── build/                          TeslaLiveCam.dylib、teslalivecam-patcher
└── dist/                           两个 deb
```

`HANDOFF-LATEST.md` 末尾也追加了本项目速览；`repo/sources/tesla-livecam/` 已有源码/README/HANDOFF/docs 快照
（`repo/scripts/import-sources.sh` 会复制本 HANDOFF.md）。

---

## 4. 构建与发布

```sh
cd ~/Desktop/iphone/plugins/tesla-livecam
sh scripts/build.sh                                   # build/TeslaLiveCam.dylib + build/teslalivecam-patcher
python3 scripts/pack-deb.py roothide iphoneos-arm64e  # dist/...arm64e.deb
python3 scripts/pack-deb.py rootless iphoneos-arm64   # dist/...arm64.deb

cd ~/Desktop/iphone/repo
sh scripts/update.sh                                  # pull -> 汇总 dist -> repo.py -> 同步 sources -> commit + push
```

注意：`repo.py` 会收 `../plugins/*/dist` 下每个包×架构的最新版；`update.sh` 是全局扫描，
可能顺带把其他插件的新 dist 版本发布出去（本次就带上了 watrans 0.8.2）。只发单个包时，
先确认其它 dist 是否可公开。

---

## 5. 真机验证步骤（等 `.28` 在线后按顺序做）

前置：iPhone 15 Pro（`.28`，iOS 17.0 Relaxin + roothide）已装 Tesla 4.63.5
（`com.teslamotors.TeslaApp`）。不要先装 deb 再装 App，否则 postinst 找不到 Tesla。

1. 装 deb：
   ```sh
   scp dist/com.pandan.teslalivecam_1.0.1_iphoneos-arm64e.deb mobile@DEVICE_IP:/var/mobile/
   ssh mobile@DEVICE_IP 'sudo dpkg -i /var/mobile/com.pandan.teslalivecam_1.0.1_iphoneos-arm64e.deb'
   ```
   看 dpkg 输出是否出现 `main.jsbundle patched OK ...` 或 `already patched`；
   若原生工具 exec 失败，应看到 bash 兜底脚本的输出。装完 respring / 强杀 Tesla 再启动
   （运行中的进程不会补注入新 tweak）。
2. 核对磁盘 bundle：
   ```sh
   md5sum /var/containers/Bundle/Application/*/Tesla*.app/main.jsbundle   # 期望 4306efc42e047554a87ccfbd95469e93
   ls -la /var/containers/Bundle/Application/*/Tesla*.app/main.jsbundle*
   ```
   应有 `main.jsbundle.teslalivecam.orig`。
3. 冷启动 Tesla App（`uiopen -b com.teslamotors.TeslaApp` 或手动点开）。
4. 查日志：
   ```sh
   find /var/mobile/Containers/Data/Application -name teslalivecam.log
   ```
   期望：
   ```
   [TeslaLiveCam] loaded (bundle=com.teslamotors.TeslaApp)
   [TeslaLiveCam] keychain hook installed: SecItemAdd (slot offset 0x3b7a808)
   ...（4 条 keychain hook installed）
   [TeslaLiveCam] main.jsbundle already patched: .../main.jsbundle
   ```
   若出现 `keychain hook ... GOT mismatch` 说明主二进制不是 4.63.5 或不是预期 arm64 版本；
   若出现 `main.jsbundle not writable ... need root patcher` 说明 postinst 没打上，看第 5 步。
5. 手动补救（root shell）：
   ```sh
   /usr/libexec/teslalivecam-patcher --patch-all        # 或 /var/jb/usr/libexec/... (rootless 布局)
   /usr/bin/bash /usr/libexec/teslalivecam-patch.sh     # 兜底脚本，路径同理
   ```
6. 功能验收（需车机侧已满足上游 README 第四章：`GUI_mobileCameraAccessEnabled=true`、
   `FEATURE_CamViewerServiceEnabled=true`、`Premium`、`hermes-livestream` run、哨兵模式开）：
   - 首页出现「实时摄像头 / 已启用哨兵模式」行；
   - 两个黄色感叹号（逾期付款 / 需要身份验证）消失；
   - 「手机钥匙」出现「设置」按钮，冷启动不用重登；
   - 点「实时摄像头」能进 `VehicleCamerasScreen` 看画面。
7. 卸载回归：
   ```sh
   sudo dpkg -r com.pandan.teslalivecam
   md5sum .../main.jsbundle    # 应回到 e57981d142202c119183483525663411（或装 v5 时不变）
   ```

---

## 6. 已验证 / 未验证

已做（本地，2026-12-28）：

- 下载上游 v5 IPA（680,916,098 B），解出真实 `main.jsbundle`：size / md5 / tail SHA1 /
  4 个函数字节 / 5 处跳转字节全部与代码常量一致。
- 真实 `TeslaV4Unreal` 二进制：arm64 thin、`minos 17.0`、bundle id 正确；
  `dyld_info -fixups` 的 4 个 GOT 槽位与代码一致。
- 合成 130,755,079 B 文件分别跑原生工具与 bash 脚本：输出逐字节相同（含末尾 SHA1），
  备份 md5 正确，无 tmp 残留，二次运行幂等，md5 不匹配时不动原文件。
- 二进制静态检查：fat arm64+arm64e、ad-hoc 签名、helper 两个 entitlements、deb 解包路径正确。

未做 / 风险：

- **未上机**：postinst 在真机 root 环境下的实际输出、`.28` 上 trustcache / bash 兜底是否按预期触发、
  TweakInject 是否注入 Tesla（filter 路径与 `.28` 已有插件一致）、钥匙串 hook 是否命中，都还没现场看到。
- 车机侧条件不满足时，bundle 补丁成功也只会「有入口没画面」，不是本插件的问题。
- Tesla 升级到 4.63.5 之后的版本：bundle size/md5 对不上会跳过（不会破坏 App），
  但入口/横幅不会生效，钥匙串 GOT 槽位校验不匹配也会跳过——需要按上游 docs/technical.md 重新定位偏移。
- 先装 deb、后装 Tesla 的情况：postinst 不会自动重跑，需要重新 `dpkg -i` 或手动跑 patcher。

---

## 7. 后续可做

1. 真机（`.28`）按第 5 节跑一遍，把实测输出补到 `docs/EVIDENCE.md`；有问题优先看 dpkg 输出和
   App 容器 `tmp/teslalivecam.log`。
2. 如果 Tesla 安装后更新频繁，可考虑加一个开机/目录监听的 root LaunchDaemon 自动补 bundle；
   当前方案没加，保持「postinst + 手动重跑」。
3. 适配新版 Tesla：用 `hermes-dec` 重新定位 4 函数 + 5 跳转（上游方法），并重新跑
   `dyld_info -fixups` 找 GOT 槽位；把新常量放进 `TLBundlePatch.m` / `patch.sh` 并改 md5/size。
4. 把本 HANDOFF.md 也纳入 `repo/sources/tesla-livecam/`（改 import-sources.sh 后重跑 update.sh）。
