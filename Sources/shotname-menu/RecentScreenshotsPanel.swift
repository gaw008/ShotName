import AppKit
import ScreenshotNaming
import SwiftUI

struct RecentScreenshotsPanel: View {
    let model: RecentScreenshotsModel
    let config: MenuConfig

    var body: some View {
        VStack(alignment: .leading) {
            switch model.items {
            case .failure(let error):
                Text("读取截图失败：\(String(describing: error))")
            case .success(let items) where items.isEmpty:
                Text("还没有截图")
            case .success(let items):
                ForEach(items) { item in
                    ScreenshotRow(item: item, thumbnailSize: config.thumbnailSize)
                }
            }
            Divider()
            Button("退出") { NSApplication.shared.terminate(nil) }
        }
        .padding()
        .frame(width: config.panelWidth, alignment: .leading)
        .task { await model.keepRefreshed() }
    }
}

private struct ScreenshotRow: View {
    let item: ScreenshotItem
    let thumbnailSize: Double

    var body: some View {
        let screenshot = item.screenshot
        HStack {
            Group {
                switch item.thumbnail {
                case .success(let image):
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                case .failure(let error):
                    Image(systemName: "exclamationmark.triangle").help("缩略图失败：\(String(describing: error))")
                }
            }
            .frame(width: thumbnailSize, height: thumbnailSize)
            VStack(alignment: .leading) {
                Text(screenshot.url.deletingPathExtension().lastPathComponent).lineLimit(2)
                Text("\(screenshot.category ?? "待归档") · \(screenshot.modified.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .overlay(FileInteraction(url: screenshot.url, dragImage: dragImage))
    }

    /// 拖动时跟着鼠标的图：有缩略图用缩略图，否则用系统给这个文件的图标。
    private var dragImage: NSImage {
        switch item.thumbnail {
        case .success(let image):
            let scale = thumbnailSize / Double(max(image.width, image.height))
            return NSImage(cgImage: image, size: NSSize(width: Double(image.width) * scale, height: Double(image.height) * scale))
        case .failure:
            return NSWorkspace.shared.icon(forFile: item.screenshot.url.path)
        }
    }
}

/// 覆盖在一行上的 AppKit 视图，承担这一行的全部鼠标交互：单击打开、右键菜单、拖出文件。
/// 不用 SwiftUI 的 onDrag，是因为它不让调用方限定拖放操作；这里只允许"复制"，
/// 拖进访达等目标时得到的是副本，资料库里的原文件不会被移走。
private struct FileInteraction: NSViewRepresentable {
    let url: URL
    let dragImage: NSImage

    func makeNSView(context: Context) -> FileInteractionView { FileInteractionView() }

    func updateNSView(_ view: FileInteractionView, context: Context) {
        view.url = url
        view.dragImage = dragImage
    }
}

private final class FileInteractionView: NSView, NSDraggingSource {
    var url: URL!
    var dragImage: NSImage!
    /// 按下后还没开始拖动时保留按下事件；松开时仍在，说明这是一次单击。
    private var pendingMouseDown: NSEvent?

    /// 面板不是主窗口时第一下点击也要生效，不能只用来激活窗口。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        pendingMouseDown = event
    }

    override func mouseDragged(with event: NSEvent) {
        guard let mouseDown = pendingMouseDown else { return }
        pendingMouseDown = nil
        let location = convert(mouseDown.locationInWindow, from: nil)
        let size = dragImage.size
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(NSRect(x: location.x - size.width / 2, y: location.y - size.height / 2, width: size.width, height: size.height), contents: dragImage)
        beginDraggingSession(with: [item], event: mouseDown, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        guard pendingMouseDown != nil else { return }
        pendingMouseDown = nil
        let url = url!
        NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { FileHandle.standardError.write(Data("打开 \(url.path) 失败：\(error)\n".utf8)) }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let reveal = NSMenuItem(title: "在访达中显示", action: #selector(revealInFinder), keyEquivalent: "")
        reveal.target = self
        menu.addItem(reveal)
        return menu
    }

    @objc private func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}
