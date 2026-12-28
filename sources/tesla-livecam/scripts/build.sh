#!/bin/sh
# 构建 TeslaLiveCam.dylib 和 root 补丁工具 teslalivecam-patcher（arm64 + arm64e 胖二进制）
set -e
cd "$(dirname "$0")/.."
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
mkdir -p build

COMMON="-arch arm64 -arch arm64e -miphoneos-version-min=15.0 -isysroot $SDK \
    -fobjc-arc -fblocks -O2 -fvisibility=hidden -ffile-prefix-map=$PWD=. \
    -Wall -Wextra -Wno-unused-parameter -Wno-unused-function \
    -Wno-deprecated-declarations -Wno-nullability-completeness \
    -Wno-unguarded-availability-new -Wl,-no_warn_inits"

# 1) tweak dylib
clang -x objective-c $COMMON \
    -dynamiclib \
    -install_name /usr/lib/TweakInject/TeslaLiveCam.dylib \
    -framework Foundation -framework Security \
    src/TeslaLiveCam.m src/TLBundlePatch.m -o build/TeslaLiveCam.dylib

# 2) root CLI patcher
clang -x objective-c $COMMON \
    -framework Foundation \
    src/TLLPatcher.m src/TLBundlePatch.m -o build/teslalivecam-patcher

# sign LAST
codesign -f -s - build/TeslaLiveCam.dylib
# root 工具必须带 platform-application + no-sandbox，否则即便以 root 运行也进沙箱，
# 无法读写 /var/containers/Bundle/Application（与 jbb-installed 同款配置）
codesign -f -s - --entitlements packaging/patcher.entitlements build/teslalivecam-patcher
codesign -d --entitlements - build/teslalivecam-patcher 2>&1 | head -20
lipo -info build/TeslaLiveCam.dylib
lipo -info build/teslalivecam-patcher
ls -lh build/TeslaLiveCam.dylib build/teslalivecam-patcher
