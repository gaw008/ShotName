#!/bin/bash
# 用法：./uninstall.sh
# 撤掉 install.sh 做的系统改动。本来就没装的部分视为已完成，可重复运行。
# 不动收件箱、资料库里的截图，也不删日志。
set -euo pipefail

repo=$(cd "$(dirname "$0")" && pwd)
cd "$repo"
bin_dir="$HOME/.local/bin"
log_dir="$HOME/Library/Logs/shotname"
domain="gui/$(id -u)"

# 自启项和程序清单都从模板得到，与 install.sh 装的保持一致。
for template in launchd/*.plist; do
  label=$(basename "$template" .plist)
  if launchctl print "$domain/$label" >/dev/null 2>&1; then
    launchctl bootout "$domain/$label"
  fi
  rm -f "$HOME/Library/LaunchAgents/$label.plist"
done
for name in $(sed -n 's|.*<string>__BIN__/\([^<]*\)</string>.*|\1|p' launchd/*.plist); do
  rm -f "$bin_dir/$name"
done

for key in location show-thumbnail; do
  if defaults read com.apple.screencapture "$key" >/dev/null 2>&1; then
    defaults delete com.apple.screencapture "$key"
  fi
done
killall SystemUIServer

inbox=$(plutil -extract filing.inbox raw config.json)
library=$(plutil -extract filing.libraryRoot raw config.json)
echo "已卸载。系统截图恢复保存到桌面，浮动缩略图恢复。"
echo "以下内容保留未动：收件箱 ${inbox/#\~/$HOME}，资料库 ${library/#\~/$HOME}，日志 $log_dir"
