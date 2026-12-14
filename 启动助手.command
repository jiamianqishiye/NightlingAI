#!/bin/bash
# 双击即可启动 / 唤出 NightlingAI 悬浮助手。
# 优先找 /Applications 里安装的正式版；没有再看脚本同文件夹。
# 应用已在运行时，open 会触发 applicationShouldHandleReopen，聊天窗口自动弹出。
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

if [ -d "/Applications/NightlingAI.app" ]; then
    APP="/Applications/NightlingAI.app"
elif [ -d "$SCRIPT_DIR/NightlingAI.app" ]; then
    APP="$SCRIPT_DIR/NightlingAI.app"
else
    echo "未找到 NightlingAI.app（/Applications 或脚本同文件夹）"
    echo "请先运行 build.sh 编译安装。"
    exit 1
fi

if pgrep -f "NightlingAI.app/Contents/MacOS/NightlingAI" > /dev/null 2>&1; then
    echo "悬浮助手已在运行，唤出聊天窗口…"
else
    echo "正在启动悬浮助手…"
fi

/usr/bin/open "$APP"
