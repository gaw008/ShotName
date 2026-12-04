# ShotName（截图有名）

Mac 上的截图自动起名、自动归类。照常按快捷键截图，几秒后它就有了一个看得懂、搜得到的名字，并且躺在对应的分类文件夹里。全程在本机完成，截图不上传。

> **English** — ShotName watches your macOS screenshots, reads each one with on-device OCR and a small local LLM, gives it a searchable name and files it into a category folder. Nothing leaves your Mac. Names and categories are Chinese by default; the prompt and categories live in `config.json`.

截图之前（都堆在桌面，认不出哪张是哪张）：

```
~/Desktop/
├── Screenshot 2026-12-04 at 10.21.33.png
├── Screenshot 2026-12-04 at 10.22.07.png
└── Screenshot 2026-12-04 at 10.25.48.png
```

用了之后（文件名为示意）：

```
~/Pictures/截图/
├── 聊天记录/微信-和房东确认周六看房.png
├── 网页后台/阿里云-服务器续费账单.png
├── 票据支付/支付宝-转账给张三200元.png
└── 未起名/Screenshot 2026-12-04 at 10.25.48.png
```

## 它做什么

- **自动起名**：读出截图里的文字，起一个「应用或网站-具体事情」格式的中文名。
- **自动归类**：聊天记录、网页后台、工作系统、文档资料、票据支付、其他。分类和说明都能在 `config.json` 里改。
- **截完直接粘贴**：新截图约 1 秒后自动进剪贴板，在任何窗口 Cmd+V 即可，多块屏幕时不用再拖浮动缩略图。
- **菜单栏"最近截图"**：点一下列出最近 5 张，左键打开，右键在访达中显示，也可以直接拖进聊天窗口或文档。
- **可撤销**：一条命令把所有归档过的截图放回原处、恢复原名。
- **不上传**：文字识别用系统自带的 Vision，起名用本机运行的小模型，程序只访问 `127.0.0.1`。

## 局限（先说清楚）

- **没有文字的截图起不了名**。照片、图表这类图会原样进「未起名」文件夹。它靠的是识别文字，不是看图。
- **名字偶尔不准**。用的是 4B 的小模型，认错应用名、分类偏向「其他」都会发生。提示词在 `config.json` 里，可以按自己的截图习惯调。
- **只处理安装之后新截的图**，不会去动已有的截图。
- 只在 Apple Silicon（M1 Max）、macOS 26 上实测过。

## 需要什么

- macOS 14 或更高，Apple Silicon。
- Xcode 或 Swift 6 工具链（用来编译）。
- [llama.cpp](https://github.com/ggml-org/llama.cpp)：`brew install llama.cpp`。
- 模型文件约 2.4 GB；模型服务常驻内存约 3 GB。

## 安装

```sh
brew install llama.cpp
```

下载模型 [Spark-X2.5-4B 的 Q4_K_M 版本](https://huggingface.co/XHToken/Spark-X2.5-4B-GGUF)（Apache-2.0），放在哪里都行：

```sh
curl -L -o ~/Downloads/Spark-X2.5-4B-Q4_K_M.gguf https://huggingface.co/XHToken/Spark-X2.5-4B-GGUF/resolve/main/Spark-X2.5-4B-Q4_K_M.gguf
```

然后：

```sh
git clone https://github.com/gaw008/ShotName.git
cd ShotName
./install.sh --model ~/Downloads/Spark-X2.5-4B-Q4_K_M.gguf
```

`install.sh` 会做这些事，装之前请知悉：

1. 编译，并把 `shotname`、`shotname-menu` 拷到 `~/.local/bin`。
2. 在 `~/Library/LaunchAgents` 装三个登录自启项：模型服务（`com.shotname.model`）、监听（`com.shotname.watch`）、菜单栏（`com.shotname.menu`）。
3. **把系统截图的保存位置改到收件箱**（默认 `~/Pictures/截图收件箱`），并**关掉截图后右下角的浮动缩略图**，这样文件立刻落地、能马上进剪贴板。

装好后**不要移动或删除这个仓库文件夹**：自启项直接读这里的 `config.json`。模型文件同理。挪了位置就重新运行一次 `install.sh`。

想用别的模型也可以：任何 llama.cpp 能加载的 GGUF 都行，把路径传给 `--model`，并按需调整 `config.json` 里的 `requestOptions`。

## 使用

照常截图（Cmd+Shift+3 / 4 / 5）。之后：

- 约 1 秒后截图已在剪贴板里。
- 几秒后文件从收件箱移到 `~/Pictures/截图/分类/名字.png`。
- 点菜单栏图标可以看到最近 5 张。
- 运行情况看日志：`~/Library/Logs/shotname/watch.log`。

## 调整

所有可调的东西都在 `config.json`（各段含义见文末「配置」）。改完重新运行一次 `./install.sh --model …` 即可生效，重复运行是安全的。

## 撤销与卸载

把归档过的截图全部放回原处并恢复原名（先停监听，否则放回去的文件会被再次归档）：

```sh
launchctl bootout gui/$(id -u)/com.shotname.watch
```

```sh
~/.local/bin/shotname undo --config config.json
```

卸载：

```sh
./uninstall.sh
```

卸载会移除三个自启项和两个可执行文件，并把截图保存位置、浮动缩略图恢复为系统默认。已归档的截图、日志都留在原处不动。

---

以下是各命令的行为细节，给想手动运行或参与开发的人看。

## 手动运行

三个命令加一个菜单栏程序：

- `shotname dry-run`：只读试跑，生成对照报告，不改动任何源图片。
- `shotname watch`：监听收件箱，把写完的截图改名并移入资料库。
- `shotname undo`：把资料库里所有由本工具移动过的文件放回原路径、恢复原名。
- `shotname-menu`：菜单栏"最近截图"。

### 1. 启动本地模型服务

```sh
llama-server -m ~/Downloads/Spark-X2.5-4B-Q4_K_M.gguf --port 18123 --host 127.0.0.1 -c 4096 -ngl 99
```

`curl http://127.0.0.1:18123/health` 返回 `{"status":"ok"}` 即就绪（约 6 秒）。端口要与 `config.json` 里的 `naming.endpoint` 一致。`shotname` 本身不负责启停模型服务。

```sh
swift build -c release
```

### 2. 试跑（只读）

想先看看它会给你的截图起什么名字、又不想动任何文件，用这个：

```sh
.build/release/shotname dry-run --config config.json --out reports/dry-run.html ~/Desktop/Screenshot*.png
```

每处理完一张在终端打一行：起名成功为 `原文件名 → 建议名 [分类] 文字数 耗时秒`，起不了名为 `原文件名 ✗ 原因`。识别文字少于 `minRecognizedCharacters` 的图不请求模型，直接记为"文字太少"。起不了名（文字太少、图片读不了、模型给不出可用名字）只是报告里的一行，不中断整批；模型服务连不上、返回非 200 等环境错误会让整次试跑直接失败退出（退出码 1）。报告写出即退出码 0。结束后用浏览器打开报告。

`reports/` 里的报告内嵌截图缩略图，属于隐私数据，已被 `.gitignore` 排除。

### 3. 自动归档

前置条件：

- 模型服务已在运行（见第 1 节）。
- 收件箱与资料库在同一个卷上。移动用原子重命名，跨卷会直接报错，不做复制再删除。
- 收件箱文件夹已存在。

```sh
.build/release/shotname watch --config config.json
```

启动时先处理收件箱里已有的文件，之后收件箱一有变化就再处理一遍。按 Ctrl-C（或发 SIGTERM）正常退出。

- 只处理收件箱顶层、名字不以 `.` 开头、扩展名属于图片的普通文件；子文件夹、隐藏文件、录屏等一律不碰。
- 最后修改时间距今不足 `settleSeconds` 秒的文件视为还在写入，稍后自动再看。
- 新截图自动进剪贴板：每一遍处理在起名之前，若有新写完的截图，就把其中最后修改时间最新的一张放进系统剪贴板（图片本身，不是文件路径），输出 `已复制到剪贴板：文件名（截图后 X.X 秒）`。watch 启动时收件箱里已写完的文件不放；同一个文件只放一次（模型服务不可用而留在收件箱的不会反复放）。放剪贴板失败只输出一行 `错误：…`，文件照常起名归档。
- 起了名：移到 `资料库/分类/名字.扩展名`（扩展名转小写），输出 `原文件名 → 分类/新名字`。
- 起不了名：移到 `资料库/未起名/原文件名`，输出 `原文件名 → 未起名：原因`。
- 绝不覆盖：目标已有同名文件时依次用 `名字 2`、`名字 3`……
- 模型服务不可用：输出 `错误：…`，出错的文件和排在它后面的文件原样留在收件箱；watch 不退出、不自动重试，收件箱下次有变化（如再截一张图）时再处理。
- 每个被移动的文件，原始绝对路径记在它自己的扩展属性 `com.shotname.original-path#S` 上，这是撤销的唯一依据；事后在资料库里手动改名、挪动都不影响撤销。

### 4. 撤销

**先停掉 watch**，否则放回收件箱的文件会被再次归档。

```sh
.build/release/shotname undo --config config.json
```

扫描资料库里所有带上述扩展属性的文件，放回原路径并去掉属性（原文件夹不存在就新建）。原路径已被别的文件占用的不覆盖，文件留在资料库、属性保留，输出里标明；腾出原路径后可再次撤销。末尾打印统计。撤销后留下的空分类文件夹不清理。

### 5. 菜单栏"最近截图"

```sh
.build/release/shotname-menu --config config.json
```

菜单栏出现一个图标（不在 Dock 里），点开是一个小面板，列出最近 `menu.recentCount` 张截图：缩略图、名字（文件名去掉扩展名）、分类和时间。还在收件箱、尚未归档的显示为"待归档"。

- 左键点一下：用系统默认应用打开。
- 右键：菜单里选"在访达中显示"。
- 拖到别的应用（聊天窗口、访达、文档）：拖出去的是文件本身。只允许"复制"，拖进访达得到的是副本，资料库里的原文件不动。
- 没有截图时显示"还没有截图"；读文件夹出错时面板里直接显示错误。底部"退出"结束程序，下次登录再自动启动。

它只读文件夹、不改动任何文件，也不接管监听（归档仍由 `shotname watch` 负责），两者互不依赖。数据现读：收件箱顶层，加上资料库下一层各分类文件夹里的图片（判定规则与归档相同），按最后修改时间从新到旧取前几张；资料库根目录顶层的文件、分类文件夹里更深层的文件不算。资料库还不存在时视为空。面板打开时立即读一次，开着时每 `menu.refreshSeconds` 秒重读，所以刚截的图归档改名后列表会跟着换成新路径；面板关着时不读。

普通可执行文件即可显示菜单栏图标，不需要打包成 `.app`。

## 配置

`config.json` 分四段：

- `naming`（模型地址、模型名、提示词、分类清单、请求参数、识别语言、最少识别字数、长度上限）交给起名。提示词里的 `{{ocr_text}}` 会被识别出的文字替换，`{{categories}}` 会被替换为分类清单，每行 `- 名称：说明`。`categories` 里每项的 `name` 和 `description` 写在一起；模型只能从各 `name` 里选分类（由输出 schema 的 enum 约束），名字长度由 schema 的 `maxLength`（取 `maxNameLength`）约束。
- `filing`：`inbox` 收件箱、`libraryRoot` 资料库根目录（都支持 `~`）、`unnamedFolder` 起不了名的子文件夹名、`settleSeconds` 视为写完前需静置的秒数。收件箱和资料库要在同一个卷上；别放进 iCloud 同步的文件夹（桌面、文稿）。
- `report`（缩略图宽度）只给试跑报告用。
- `menu` 只给菜单栏程序用：`recentCount` 列出的张数、`thumbnailSize` 缩略图最大边长（点）、`panelWidth` 面板宽度（点）、`refreshSeconds` 面板开着时的重读间隔（秒）。

`requestOptions` 里的 `reasoning_format: "none"` 和 `chat_template_kwargs.enable_thinking: false` 都需要：前者防止 llama-server 把模型自写的思考标签之后的输出归入不受 schema 约束的 `reasoning_content`；去掉后者时 llama-server 对带 schema 的请求返回 HTTP 400。

## 许可证

[MIT](LICENSE)
