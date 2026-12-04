# ShotName

**English** | [简体中文](README.zh-CN.md)

Automatic naming and filing for Mac screenshots. Take a screenshot the way you always do; a few seconds later it has a readable, searchable name and sits in the right category folder. Everything runs on your Mac — screenshots are never uploaded.

![Demo: screenshots taken on the left, named and categorized files appearing in the folder on the right](docs/demo.en.gif)

The windows on the left are made-up content; the file names and categories on the right were generated live by the tool, unedited. Without it they would all be called `Screenshot 2026-12-04 at 9.50.07 PM.png` and pile up on the desktop.

> **Language note.** ShotName was built for Chinese first. The default `config.json` names and categorizes in Chinese, and the tool's own interface text (menu bar panel, log and installer messages) is Chinese. For English names, categories and folders, switch to the bundled English configuration before installing (see Install). This README describes the English configuration, and the demo above was recorded with it. The Chinese configuration is the one in daily use; the English one has only been tried on a handful of screenshots, so expect to tune its prompt.

## What it does

- **Names screenshots**: reads the text in the image and gives it a name in the form `app or site - what it is about`.
- **Files them by category**: Chats, Web Consoles, Work Systems, Documents, Payments, Other. Categories and their descriptions are editable in `config.json`.
- **Paste right after capturing**: a new screenshot is on the clipboard about a second later, so Cmd+V works in any window. With several displays you no longer have to drag the floating thumbnail across screens.
- **"Recent screenshots" in the menu bar**: one click lists the latest 5. Click to open, right-click to reveal in Finder, or drag one straight into a chat window or a document.
- **Undoable**: one command puts every filed screenshot back where it came from, under its original name.
- **Nothing is uploaded**: text recognition uses the system's Vision framework, naming uses a small model running locally, and the tool only talks to `127.0.0.1`.

## Limitations (up front)

- **Screenshots without text cannot be named.** Photos and charts go to an "unnamed" folder under their original name. The tool reads text; it does not look at the picture.
- **Names are sometimes off.** It uses a small 4B model, so it can misread an app name or fall back to "other" too often. The prompt lives in `config.json` and can be tuned to your own screenshots.
- **Only screenshots taken after installing are processed.** Existing ones are left alone.
- Tested only on Apple Silicon (M1 Max) with macOS 26.

## Requirements

- macOS 14 or later, Apple Silicon.
- Xcode or a Swift 6 toolchain (to build).
- [llama.cpp](https://github.com/ggml-org/llama.cpp): `brew install llama.cpp`.
- About 2.4 GB for the model file; the model server keeps about 3 GB of memory resident.

## Install

```sh
brew install llama.cpp
```

Download the [Q4_K_M build of Spark-X2.5-4B](https://huggingface.co/XHToken/Spark-X2.5-4B-GGUF) (Apache-2.0) and put it anywhere:

```sh
curl -L -o ~/Downloads/Spark-X2.5-4B-Q4_K_M.gguf https://huggingface.co/XHToken/Spark-X2.5-4B-GGUF/resolve/main/Spark-X2.5-4B-Q4_K_M.gguf
```

Then:

```sh
git clone https://github.com/gaw008/ShotName.git
cd ShotName
```

For English names, categories and folders, switch to the English configuration (skip this to keep the Chinese default):

```sh
cp config.en.json config.json
```

Then install:

```sh
./install.sh --model ~/Downloads/Spark-X2.5-4B-Q4_K_M.gguf
```

`install.sh` does the following — know this before you run it:

1. Builds the project and copies `shotname` and `shotname-menu` to `~/.local/bin`.
2. Installs three login items in `~/Library/LaunchAgents`: the model server (`com.shotname.model`), the watcher (`com.shotname.watch`) and the menu bar app (`com.shotname.menu`).
3. **Changes where macOS saves screenshots** to the inbox folder (`filing.inbox` in `config.json`) and **turns off the floating thumbnail** shown after a capture, so the file lands immediately and can go to the clipboard right away.

After installing, **do not move or delete this repository folder**: the login items read `config.json` from it. The same goes for the model file. If you move either, run `install.sh` again.

Other models work too: any GGUF that llama.cpp can load. Pass its path to `--model` and adjust `requestOptions` in `config.json` as needed.

## Usage

Take screenshots as usual (Cmd+Shift+3 / 4 / 5). Then:

- About a second later the screenshot is on the clipboard.
- A few seconds later the file moves from the inbox to `<library>/<category>/<name>.png` (`filing.libraryRoot` in `config.json`).
- Click the menu bar icon to see the latest 5.
- To see what it is doing, read the log: `~/Library/Logs/shotname/watch.log`.

## Customizing

Everything adjustable is in `config.json` (see "Configuration" at the end). After editing it, run `./install.sh --model …` again to apply the change. Running it repeatedly is safe.

## Undo and uninstall

Put every filed screenshot back where it was, under its original name (stop the watcher first, otherwise the restored files get filed again):

```sh
launchctl bootout gui/$(id -u)/com.shotname.watch
```

```sh
~/.local/bin/shotname undo --config config.json
```

Uninstall:

```sh
./uninstall.sh
```

This removes the three login items and the two executables, and resets the screenshot location and the floating thumbnail to the macOS defaults. Filed screenshots and logs stay where they are.

---

The rest describes each command in detail, for people who want to run things by hand or contribute. The tool prints its messages in Chinese; the formats below describe their structure.

## Running by hand

Three commands and a menu bar app:

- `shotname dry-run`: read-only trial run that writes a comparison report and changes no source image.
- `shotname watch`: watches the inbox, renames finished screenshots and moves them into the library.
- `shotname undo`: puts every file this tool moved back at its original path, under its original name.
- `shotname-menu`: the "recent screenshots" menu bar app.

### 1. Start the local model server

```sh
llama-server -m ~/Downloads/Spark-X2.5-4B-Q4_K_M.gguf --port 18123 --host 127.0.0.1 -c 4096 -ngl 99
```

It is ready when `curl http://127.0.0.1:18123/health` returns `{"status":"ok"}` (about 6 seconds). The port must match `naming.endpoint` in `config.json`. `shotname` itself does not start or stop the model server.

```sh
swift build -c release
```

### 2. Dry run (read-only)

To see what names it would give your screenshots without touching any file:

```sh
.build/release/shotname dry-run --config config.json --out reports/dry-run.html ~/Desktop/Screenshot*.png
```

It prints one line per image: `<original name> → <suggested name> [<category>] <character count> <seconds>` when a name was produced, `<original name> ✗ <reason>` when not. Images with fewer recognized characters than `minRecognizedCharacters` are not sent to the model and are recorded as "too little text". An image that cannot be named (too little text, unreadable image, no usable answer from the model) is just one row in the report and does not stop the batch; environment errors such as an unreachable model server or a non-200 response abort the whole run (exit code 1). Once the report is written the exit code is 0. Open the report in a browser afterwards.

Reports in `reports/` embed thumbnails of your screenshots and are private data; the folder is excluded by `.gitignore`.

### 3. Automatic filing

Preconditions:

- The model server is running (section 1).
- The inbox and the library are on the same volume. Files are moved with an atomic rename; a cross-volume move fails outright instead of falling back to copy-and-delete.
- The inbox folder exists.

```sh
.build/release/shotname watch --config config.json
```

On start it processes what is already in the inbox, then processes the inbox again whenever it changes. Ctrl-C (or SIGTERM) exits cleanly.

- Only regular files at the top level of the inbox whose name does not start with `.` and whose extension is an image type are processed. Subfolders, hidden files, screen recordings and the like are never touched.
- A file modified less than `settleSeconds` seconds ago is treated as still being written and is looked at again shortly.
- New screenshots go to the clipboard: before naming, each pass puts the most recently modified newly finished screenshot on the system clipboard (the image itself, not a file path) and prints a line saying so. Files already finished when `watch` starts are not copied; a file is copied only once (a file left in the inbox because the model server was unavailable is not copied again). If copying fails, one error line is printed and the file is named and filed as usual.
- Named: moved to `<library>/<category>/<name>.<extension>` (extension lowercased), printing `<original name> → <category>/<new name>`.
- Not nameable: moved to `<library>/<unnamedFolder>/<original name>`, printing the reason.
- Never overwrites: if the target name is taken it tries `<name> 2`, `<name> 3`, and so on.
- Model server unavailable: an error line is printed, and the failing file and the files after it stay in the inbox untouched. `watch` does not exit and does not retry by itself; they are processed the next time the inbox changes (for example when you take another screenshot).
- Each moved file carries its original absolute path in its own extended attribute `com.shotname.original-path#S`. That attribute is the only basis for undo; renaming or moving files inside the library afterwards does not break it.

### 4. Undo

**Stop `watch` first**, otherwise files put back into the inbox get filed again.

```sh
.build/release/shotname undo --config config.json
```

It scans the library for every file carrying that extended attribute, moves it back to its original path and removes the attribute (creating the original folder if it no longer exists). If the original path is occupied by another file, nothing is overwritten: the file stays in the library with the attribute intact and the output says so; once the path is free you can run undo again. A summary is printed at the end. Empty category folders left behind are not removed.

### 5. "Recent screenshots" in the menu bar

```sh
.build/release/shotname-menu --config config.json
```

An icon appears in the menu bar (not in the Dock). Clicking it opens a small panel listing the latest `menu.recentCount` screenshots: thumbnail, name (file name without extension), category and time. Screenshots still in the inbox, not yet filed, are marked as pending.

- Click: opens it with the default app.
- Right-click: a menu with a "Show in Finder" item.
- Drag to another app (a chat window, Finder, a document): what you drag out is the file itself. Only "copy" is allowed, so dropping into Finder gives you a copy and the original stays in the library.
- With no screenshots the panel says so; if reading the folders fails, the error is shown in the panel. The Quit button at the bottom ends the app until the next login.

It only reads folders — it changes no files and does not take over watching (filing is still done by `shotname watch`); the two are independent. Data is read fresh each time: the top level of the inbox plus the images one level down in the library's category folders (same rule as filing for what counts as an image), newest first by modification time. Files at the top level of the library root and files deeper inside category folders are not included. A library that does not exist yet counts as empty. The panel reads once when opened and re-reads every `menu.refreshSeconds` seconds while open, so a screenshot that gets named and filed switches to its new path in the list; nothing is read while the panel is closed.

A plain executable is enough to show a menu bar icon; no `.app` bundle is needed.

## Configuration

`config.json` has four sections:

- `naming` (model endpoint, model name, prompt, category list, request options, OCR languages, minimum recognized characters, name length limit) is used for naming. In the prompt, `{{ocr_text}}` is replaced with the recognized text and `{{categories}}` with the category list, one `- name: description` line each. Each entry in `categories` holds its `name` and `description` together; the model can only pick a category from those `name`s (enforced by an enum in the output schema), and the name length is enforced by the schema's `maxLength` (taken from `maxNameLength`).
- `filing`: `inbox`, `libraryRoot` (both accept `~`), `unnamedFolder` (subfolder for screenshots that could not be named) and `settleSeconds` (how long a file must sit untouched before it counts as finished). The inbox and the library must be on the same volume; keep them out of iCloud-synced folders (Desktop, Documents).
- `report` (thumbnail width) is only used by the dry-run report.
- `menu` is only used by the menu bar app: `recentCount` (how many to list), `thumbnailSize` (longest thumbnail edge, in points), `panelWidth` (points) and `refreshSeconds` (re-read interval while the panel is open).

`config.en.json` is the same configuration in English: English prompt, English category names and English folder names (`~/Pictures/Screenshots Inbox`, `~/Pictures/Screenshots`, `Unnamed`). The tool only ever reads the file you pass with `--config`; the installer uses `config.json`.

Both `reasoning_format: "none"` and `chat_template_kwargs.enable_thinking: false` in `requestOptions` are required: the former stops llama-server from routing everything after the model's self-written thinking tags into `reasoning_content`, which the schema does not constrain; without the latter, llama-server answers schema-constrained requests with HTTP 400.

## License

[MIT](LICENSE)
