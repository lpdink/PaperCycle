#!/bin/bash
# 构建标准 macOS 安装磁盘映像 PaperCycle.dmg（双击挂载 → 拖入 Applications）
# 依赖：swiftc（背景绘制）+ dmgbuild（自动装入 build/dmgvenv，纯 Python，无需 Finder/AppleScript 权限）
set -euo pipefail
cd "$(dirname "$0")/.."

VENV=build/dmgvenv
if [ ! -x "$VENV/bin/dmgbuild" ]; then
    echo "==> 准备 dmgbuild 虚拟环境"
    python3 -m venv "$VENV"
    "$VENV/bin/pip" install --quiet dmgbuild
fi

echo "==> 绘制安装窗口背景"
swift Tools/make_dmg_background.swift build/dmg-bg.png

echo "==> 生成 PaperCycle.dmg"
rm -f build/PaperCycle.dmg
"$VENV/bin/dmgbuild" \
    -s Tools/dmg_settings.py \
    -D app="$PWD/build/PaperCycle.app" \
    -D bg="$PWD/build/dmg-bg.png" \
    -D icon="$PWD/build/AppIcon.icns" \
    "PaperCycle" build/PaperCycle.dmg

echo "==> 完成: build/PaperCycle.dmg"
ls -lh build/PaperCycle.dmg