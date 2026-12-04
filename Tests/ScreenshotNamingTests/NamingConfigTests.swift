import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ScreenshotNaming

/// endpoint 指向没有服务的本地端口：任何真的发出去的模型请求都会失败。
private func makeConfig(prompt: String = "文字：{{ocr_text}}。", minRecognizedCharacters: Int = 20, maxOCRCharacters: Int = 100, maxNameLength: Int = 30) -> NamingConfig {
    NamingConfig(
        endpoint: URL(string: "http://127.0.0.1:1")!,
        model: "test",
        prompt: prompt,
        categories: [
            Category(name: "聊天记录", description: "对话"),
            Category(name: "其他", description: "以上都不合适的"),
        ],
        requestOptions: [:],
        ocrLanguages: ["zh-Hans"],
        minRecognizedCharacters: minRecognizedCharacters,
        maxOCRCharacters: maxOCRCharacters,
        maxNameLength: maxNameLength
    )
}

@Suite("文件名净化")
struct FileNameTests {
    @Test func 去掉斜杠冒号和换行() {
        let name = makeConfig().fileName(from: "微信/张三:转账\n500元\r\t")
        #expect(name == "微信张三转账500元")
    }

    @Test func 首尾空白被去掉() {
        #expect(makeConfig().fileName(from: "  支付宝-账单  ") == "支付宝-账单")
    }

    @Test func 超长截断到上限() {
        let name = makeConfig(maxNameLength: 5).fileName(from: "一二三四五六七八")
        #expect(name == "一二三四五")
    }

    @Test func 截断后末尾不留空格() {
        #expect(makeConfig(maxNameLength: 3).fileName(from: "ab cd") == "ab")
    }

    @Test func 净化后为空返回nil() {
        #expect(makeConfig().fileName(from: " /:\n ") == nil)
        #expect(makeConfig().fileName(from: "..") == nil)
    }

    /// 开头的点会让改名后的文件变成隐藏文件；点与空格交替的开头也要一起去掉。中间和末尾的点保留。
    @Test func 去掉开头的点() {
        #expect(makeConfig().fileName(from: ".bashrc说明") == "bashrc说明")
        #expect(makeConfig().fileName(from: " . .. 微信-v1.2 说明.") == "微信-v1.2 说明.")
    }
}

@Suite("提示词渲染")
struct PromptTests {
    @Test func 占位符被识别文字替换() {
        #expect(makeConfig().renderPrompt(recognizedText: "你好") == "文字：你好。")
    }

    @Test func 识别文字按上限截断() {
        let prompt = makeConfig(maxOCRCharacters: 3).renderPrompt(recognizedText: "一二三四五")
        #expect(prompt == "文字：一二三。")
    }

    @Test func 分类占位符渲染为名称和说明的多行清单() {
        let prompt = makeConfig(prompt: "分类：\n{{categories}}\n文字：{{ocr_text}}").renderPrompt(recognizedText: "你好")
        #expect(prompt == "分类：\n- 聊天记录：对话\n- 其他：以上都不合适的\n文字：你好")
    }
}

/// 现场画一张 PNG 写到临时目录；text 非空时用大号黑字写在白底上。
private func writePNG(width: Int = 400, height: Int = 300, text: String = "") throws -> URL {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    if !text.isEmpty {
        let font = CTFontCreateWithName("Helvetica" as CFString, 48, nil)
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
        ])
        context.textPosition = CGPoint(x: 20, y: height / 2)
        CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
    }
    let url = FileManager.default.temporaryDirectory.appending(path: "namer-\(UUID().uuidString).png")
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    #expect(CGImageDestinationFinalize(destination))
    return url
}

/// endpoint 端口无服务：这些用例若真的请求了模型，会抛网络错误而不是返回 unnameable。
@Suite("起不了名是正常结果")
struct UnnameableTests {
    private func reason(for image: URL) async throws -> String? {
        defer { try? FileManager.default.removeItem(at: image) }
        guard case .unnameable(let reason) = try await ScreenshotNamer(config: makeConfig()).name(image) else { return nil }
        return reason
    }

    @Test func 无文字图片在请求模型之前返回文字太少() async throws {
        let reason = try await reason(for: writePNG())
        #expect(reason?.hasPrefix("文字太少") == true)
    }

    /// 报告按原因分组：文字太少的原因不能因识别到的字数不同而不同。
    @Test func 文字太少的原因与识别字数无关() async throws {
        let blank = try await reason(for: writePNG())
        let someText = try await reason(for: writePNG(width: 800, text: "Hello 42"))
        #expect(blank != nil)
        #expect(blank == someText)
    }

    /// 环境问题必须抛错，不能混进"起不了名"：否则 watch 会把文件当未起名移走。
    @Test func 模型服务连不上时抛错() async throws {
        let image = try writePNG()
        defer { try? FileManager.default.removeItem(at: image) }
        // minRecognizedCharacters 为 0：空白图也会去请求模型，而端口 1 上没有服务。
        let error = await #expect(throws: NamingError.self) {
            try await ScreenshotNamer(config: makeConfig(minRecognizedCharacters: 0)).name(image)
        }
        guard case .serviceUnreachable = error else { Issue.record("期望 serviceUnreachable，实际：\(String(describing: error))"); return }
        #expect(error.map { "\($0)".contains("\n") } == false)
    }

    @Test func 读不了的图片返回图片读不了() async throws {
        let reason = try await reason(for: writePNG(width: 2, height: 4))
        #expect(reason?.hasPrefix("图片读不了") == true)
    }
}
