import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ScreenshotNaming

/// 每个用例一个独立的临时目录。资料库默认不建，模拟刚装好、还没归档过的状态。
private struct Folders: ~Copyable {
    let root = FileManager.default.temporaryDirectory.appending(path: "recent-\(UUID().uuidString)", directoryHint: .isDirectory)
    var inbox: URL { root.appending(path: "收件箱", directoryHint: .isDirectory) }
    var library: URL { root.appending(path: "资料库", directoryHint: .isDirectory) }

    init() throws {
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    var filer: ScreenshotFiler {
        ScreenshotFiler(config: FilingConfig(inbox: inbox.path, libraryRoot: library.path, unnamedFolder: "未起名", settleSeconds: 0))
    }

    /// 在 base 下的相对路径 relativePath 放一个文件，最后修改时间设为 minutesAgo 分钟前。
    /// 查询只看扩展名不读内容，所以不必是真图片。
    @discardableResult
    func put(_ relativePath: String, under base: URL, minutesAgo: Double) throws -> URL {
        let file = base.appending(path: relativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(UUID().uuidString.utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-minutesAgo * 60)], ofItemAtPath: file.path)
        return file
    }
}

/// 只比较路径和分类，修改时间由 put 决定。
private func summary(_ screenshots: [RecentScreenshot], relativeTo root: URL) -> [String] {
    screenshots.map { "\($0.url.path.replacingOccurrences(of: root.path + "/", with: "")) [\($0.category ?? "收件箱")]" }
}

@Suite("最近截图")
struct RecentScreenshotsTests {
    @Test func 收件箱与多个分类混合_按修改时间倒序只取前N张_分类正确() throws {
        let box = try Folders()
        try box.put("Screenshot 1.png", under: box.inbox, minutesAgo: 1)
        try box.put("聊天记录/微信-张三.png", under: box.library, minutesAgo: 5)
        try box.put("票据支付/支付宝-账单.jpg", under: box.library, minutesAgo: 3)
        try box.put("未起名/Screenshot 0.png", under: box.library, minutesAgo: 2)
        try box.put("聊天记录/最旧.png", under: box.library, minutesAgo: 60)

        let recent = try box.filer.recentScreenshots(limit: 4)

        #expect(summary(recent, relativeTo: box.root) == [
            "收件箱/Screenshot 1.png [收件箱]",
            "资料库/未起名/Screenshot 0.png [未起名]",
            "资料库/票据支付/支付宝-账单.jpg [票据支付]",
            "资料库/聊天记录/微信-张三.png [聊天记录]",
        ])
        #expect(recent.first?.category == nil)
        #expect(recent.map(\.modified) == recent.map(\.modified).sorted(by: >))
    }

    /// 只看收件箱顶层和资料库下一层的分类文件夹：资料库根目录顶层的文件、分类里更深的文件、隐藏文件夹都不算。
    @Test func 隐藏文件_非图片_子文件夹_资料库根目录文件_更深层文件都不出现() throws {
        let box = try Folders()
        let keep = try box.put("聊天记录/保留.png", under: box.library, minutesAgo: 30)
        for path in [".隐藏.png", "录屏.mov", "说明.txt", "没有扩展名", "子文件夹.png/里面.png"] {
            try box.put(path, under: box.inbox, minutesAgo: 1)
        }
        for path in ["根目录顶层.png", "聊天记录/.隐藏.png", "聊天记录/更深/一层.png", ".隐藏分类/图.png", "聊天记录/文件夹.png/x.txt"] {
            try box.put(path, under: box.library, minutesAgo: 1)
        }
        try FileManager.default.createSymbolicLink(at: box.inbox.appending(path: "链接.png"), withDestinationURL: keep)
        try FileManager.default.createSymbolicLink(at: box.library.appending(path: "链接分类"), withDestinationURL: box.library.appending(path: "聊天记录"))

        let recent = try box.filer.recentScreenshots(limit: 10)

        #expect(summary(recent, relativeTo: box.root) == ["资料库/聊天记录/保留.png [聊天记录]"])
    }

    @Test func limit大于文件数时全部返回() throws {
        let box = try Folders()
        try box.put("a.png", under: box.inbox, minutesAgo: 2)
        try box.put("其他/b.png", under: box.library, minutesAgo: 1)

        let recent = try box.filer.recentScreenshots(limit: 5)

        #expect(summary(recent, relativeTo: box.root) == ["资料库/其他/b.png [其他]", "收件箱/a.png [收件箱]"])
    }

    @Test func 两个文件夹都为空时返回空() throws {
        let box = try Folders()
        try FileManager.default.createDirectory(at: box.library.appending(path: "聊天记录"), withIntermediateDirectories: true)

        #expect(try box.filer.recentScreenshots(limit: 5).isEmpty)
    }

    @Test func 资料库还不存在时只返回收件箱里的() throws {
        let box = try Folders()
        try box.put("a.png", under: box.inbox, minutesAgo: 1)

        let recent = try box.filer.recentScreenshots(limit: 5)

        #expect(summary(recent, relativeTo: box.root) == ["收件箱/a.png [收件箱]"])
    }

    @Test func 收件箱不存在时抛错() throws {
        let box = try Folders()
        try FileManager.default.removeItem(at: box.inbox)

        #expect(throws: (any Error).self) { try box.filer.recentScreenshots(limit: 5) }
    }
}

/// 现场画一张 width × height 的 PNG。
private func writePNG(width: Int, height: Int, to url: URL) throws {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    #expect(CGImageDestinationFinalize(destination))
}

@Suite("缩略图")
struct ThumbnailTests {
    @Test(arguments: [
        // (原图宽, 原图高, 宽上限, 高上限, 期望宽, 期望高)
        (1200, 800, 120, 120, 120, 80),     // 宽图，宽起限制作用
        (800, 1200, 120, 120, 80, 120),     // 高图，高起限制作用
        (1000, 1000, 300, 100, 100, 100),   // 方图，较小的上限起作用
        (2000, 500, 320, Int.max, 320, 80), // 报告的用法：只限宽度
        (60, 40, 120, 120, 60, 40),         // 小图不放大
    ])
    func 不超过上限_保持比例_不放大(_ sample: (Int, Int, Int, Int, Int, Int)) throws {
        let (width, height, maxWidth, maxHeight, expectedWidth, expectedHeight) = sample
        let file = FileManager.default.temporaryDirectory.appending(path: "thumb-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        try writePNG(width: width, height: height, to: file)

        let image = try thumbnail(of: file, maxWidth: maxWidth, maxHeight: maxHeight)

        #expect((image.width, image.height) == (expectedWidth, expectedHeight))
    }

    @Test func 源文件字节不变() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "thumb-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        try writePNG(width: 900, height: 600, to: file)
        let before = try Data(contentsOf: file)

        _ = try thumbnail(of: file, maxWidth: 64, maxHeight: 64)

        #expect(try Data(contentsOf: file) == before)
    }

    @Test func 不是图片时抛错() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "thumb-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("不是图片".utf8).write(to: file)

        #expect(throws: ThumbnailError.self) { try thumbnail(of: file, maxWidth: 64, maxHeight: 64) }
    }
}
