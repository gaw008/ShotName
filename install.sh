#!/bin/bash
# 用法：./install.sh --model <gguf 模型文件>
# 编译并安装 ShotName，注册三个开机自启项，把系统截图保存位置改成收件箱。
# 重复运行就是升级：结果与第一次相同。
set -euo pipefail

die() { echo "$1" >&2; exit 1; }

[ "$#" -eq 2 ] && [ "$1" = "--model" ] || die "用法：./install.sh --model <gguf 模型文件路径>"
command -v swift >/dev/null || die "找不到 swift：请先安装 Xcode 命令行工具（xcode-select --install）。"
command -v llama-server >/dev/null || die "找不到 llama-server：请先安装 llama.cpp（brew install llama.cpp）。"
[ -f "$2" ] || die "模型文件不存在：$2"

repo=$(cd "$(dirname "$0")" && pwd)
cd "$repo"
model="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
bin_dir="$HOME/.local/bin"
log_dir="$HOME/Library/Logs/shotname"
agents_dir="$HOME/Library/LaunchAgents"
domain="gui/$(id -u)"

# config.json 是收件箱和模型地址的唯一事实来源；这里只读取，不另写一份。
inbox=$(plutil -extract filing.inbox raw config.json)
inbox="${inbox/#\~/$HOME}"
endpoint=$(plutil -extract naming.endpoint raw config.json)   # 形如 http://127.0.0.1:18123
host_port="${endpoint#*://}"
host_port="${host_port%%/*}"
host="${host_port%:*}"
port="${host_port##*:}"

swift build -c release

# 要安装哪些程序由模板里引用的 __BIN__/<名字> 决定，不在这里另列清单。
mkdir -p "$bin_dir" "$inbox" "$log_dir" "$agents_dir"
for name in $(sed -n 's|.*<string>__BIN__/\([^<]*\)</string>.*|\1|p' launchd/*.plist); do
  # 先删再拷，得到一个新文件。升级时旧程序还在运行，直接 cp 覆盖同一个文件，
  # 系统会拿旧的代码签名校验新内容，新程序一启动就被杀掉（退出码 137）。
  rm -f "$bin_dir/$name"
  cp ".build/release/$name" "$bin_dir/$name"
done

for template in launchd/*.plist; do
  label=$(basename "$template" .plist)
  plist="$agents_dir/$label.plist"
  # 路径里若含 | & \ 会破坏这里的替换；安装路径通常不含这些字符。
  sed -e "s|__LLAMA_SERVER__|$(command -v llama-server)|g" \
      -e "s|__MODEL__|$model|g" \
      -e "s|__HOST__|$host|g" \
      -e "s|__PORT__|$port|g" \
      -e "s|__BIN__|$bin_dir|g" \
      -e "s|__CONFIG__|$repo/config.json|g" \
      -e "s|__LOGS__|$log_dir|g" \
      "$template" > "$plist"
  # bootstrap 不会替换已加载的同名服务，升级时要先卸下旧的。
  if launchctl print "$domain/$label" >/dev/null 2>&1; then
    launchctl bootout "$domain/$label"
    # bootout 返回时服务还没卸干净，这时 bootstrap 会报 "Bootstrap failed: 5: Input/output error"；
    # 等它真的不在了再装。
    while launchctl print "$domain/$label" >/dev/null 2>&1; do sleep 0.1; done
  fi
  launchctl bootstrap "$domain" "$plist"
done

defaults write com.apple.screencapture location -string "$inbox"
# 关掉浮动缩略图，截图文件才会立刻落地，监听程序马上就能处理。
defaults write com.apple.screencapture show-thumbnail -bool false
killall SystemUIServer

echo "已安装：程序在 $bin_dir，自启项在 $agents_dir/com.shotname.*.plist"
echo "截图现在保存到：$inbox"
echo "日志：$log_dir"
echo "卸载：$repo/uninstall.sh"
