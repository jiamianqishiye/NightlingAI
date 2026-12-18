#!/bin/bash
# 将 SwiftPM 编译产物组装成可直接双击运行的 macOS App Bundle
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="NightlingAI"
APP_BUNDLE="$ROOT/${APP_NAME}.app"

# 默认沿用"已安装则覆盖更新"；--no-install 只生成当前目录的 bundle，不动 /Applications
INSTALL=1
if [ "${1:-}" = "--no-install" ]; then
  INSTALL=0
fi

echo "==> [1/4] 编译 Release 版本（部署目标 macOS 12）"
swift build --disable-sandbox --package-path "$ROOT" -c release

# SwiftPM 可执行文件名仍是 OllamaFloat（源码内部标识，不随产品名改，保数据稳定）
BIN="$ROOT/.build/release/OllamaFloat"
if [ ! -x "$BIN" ]; then
  echo "!! 未找到编译产物：$BIN" >&2
  exit 1
fi

echo "==> [2/4] 组装 App Bundle"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"
cp "$BIN" "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
cp "$ROOT/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
# 图标资源（Finder 图标 / 菜单栏精灵 / 悬浮球精灵）；缺文件时不阻断构建
for icon in AppIcon.icns spirit_menu.png spirit_ball.png spirit_ball_bright.png; do
  if [ -f "$ROOT/Assets/$icon" ]; then
    cp "$ROOT/Assets/$icon" "$APP_BUNDLE/Contents/Resources/$icon"
  fi
done
chmod +x "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"

echo "==> [3/4] 移除隔离属性（本地编译产物可双击运行）"
xattr -cr "$APP_BUNDLE" 2>/dev/null || true

# 编译后自动覆盖安装到 /Applications（已安装才拷，避免强塞给不想装的用户）
INSTALLED=0
if [ "$INSTALL" = "1" ] && [ -d "/Applications/${APP_NAME}.app" ]; then
  echo "==> 自动安装：覆盖 /Applications/${APP_NAME}.app"
  # 正在运行的旧实例先退出（兼容改名前的 OllamaFloat 进程名）
  pkill -x "$APP_NAME" 2>/dev/null || true
  pkill -x "OllamaFloat" 2>/dev/null || true
  rm -rf "/Applications/${APP_NAME}.app"
  cp -R "$APP_BUNDLE" "/Applications/${APP_NAME}.app"
  xattr -cr "/Applications/${APP_NAME}.app" 2>/dev/null || true
  # 清掉改名前残留的旧 app，避免两份并存
  if [ -d "/Applications/OllamaFloat.app" ]; then
    rm -rf "/Applications/OllamaFloat.app"
    echo "    已移除旧版：/Applications/OllamaFloat.app"
  fi
  # 安装完成后移除项目目录副本，避免启动台/Spotlight 显示两份同名 App
  rm -rf "$APP_BUNDLE"
  echo "    已移除项目目录副本：$APP_BUNDLE"
  echo "    已更新：/Applications/${APP_NAME}.app（运行：open /Applications/${APP_NAME}.app）"
  INSTALLED=1
fi

echo "==> [4/4] 完成"
if [ "$INSTALLED" = "1" ]; then
  echo "    产物：/Applications/${APP_NAME}.app"
  echo "    运行：open \"/Applications/${APP_NAME}.app\""
else
  echo "    产物：$APP_BUNDLE"
  echo "    运行：open \"$APP_BUNDLE\""
fi
