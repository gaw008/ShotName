import AppKit
import UniformTypeIdentifiers

struct PasteboardWriteError: Error, CustomStringConvertible {
    let image: URL
    var description: String { "剪贴板拒绝写入：\(image.lastPathComponent)" }
}

/// 把图片文件的内容按它自身的图片类型放进剪贴板（替换剪贴板原有内容）。
/// 放的是原始字节而不是文件路径：截图几秒后就会被改名移走，路径会失效。
public func copyImageToPasteboard(_ image: URL, pasteboard: NSPasteboard = .general) throws {
    let data = try Data(contentsOf: image)
    // 类型按扩展名判定，与收件箱筛选图片的规则一致；PNG 即 public.png。
    let type = try image.resourceValues(forKeys: [.contentTypeKey]).contentType!
    pasteboard.clearContents()
    guard pasteboard.setData(data, forType: NSPasteboard.PasteboardType(type.identifier)) else {
        throw PasteboardWriteError(image: image)
    }
}
