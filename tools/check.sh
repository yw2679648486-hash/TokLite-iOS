#!/bin/sh
# 在电脑上编译并运行逻辑检查，不需要 Mac
cd "$(dirname "$0")/.." || exit 1
if [ -d /d/tool/Swift ]; then
  export PATH="/d/tool/Swift/bin:/d/tool/Swift/Toolchains/6.4.4+Asserts/usr/bin:$PATH"
  export SDKROOT='D:\tool\Swift\Platforms\6.4.4\Windows.platform\Developer\SDKs\Windows.sdk\'
fi
mkdir -p build
swiftc -swift-version 5 -o build/checks Core/*.swift Checks/main.swift && ./build/checks
