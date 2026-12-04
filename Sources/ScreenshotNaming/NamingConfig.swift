import Foundation

/// 起名所需的全部可调项，从 JSON 配置文件解码。
public struct NamingConfig: Codable, Sendable {
    /// 本地模型服务的根地址，如 http://127.0.0.1:18123
    public var endpoint: URL
    public var model: String
    /// 提示词模板。占位符 {{ocr_text}} 换成识别文字，{{categories}} 换成分类清单（每行 `- 名称：说明`）。
    public var prompt: String
    /// 允许的分类。提示词里的清单和模型输出 schema 的 enum（取各 name）都从这里派生，模型给不出清单外的分类。
    public var categories: [Category]
    /// 原样并入请求体（temperature、max_tokens、chat_template_kwargs 等模型相关旋钮）。
    /// 不得包含 model、messages、response_format，这三项由库负责。
    public var requestOptions: [String: JSONValue]
    /// 如 ["zh-Hans", "en-US"]
    public var ocrLanguages: [String]
    /// 识别文字字符数（含换行）低于此值时不起名：文字太少时模型只会编造名字。
    public var minRecognizedCharacters: Int
    /// 送进提示词的识别文字上限（字符数）。
    public var maxOCRCharacters: Int
    /// 建议文件名的最大字符数。
    public var maxNameLength: Int
}

/// 一个可选分类。名字和说明放在一起：说明只写进提示词，名字既写进提示词也是模型输出的取值。
public struct Category: Codable, Sendable {
    public var name: String
    public var description: String
}

extension NamingConfig {
    static let ocrPlaceholder = "{{ocr_text}}"
    static let categoriesPlaceholder = "{{categories}}"

    /// 填好分类清单和截断后的识别文字。
    /// 先填分类再填识别文字：截图文字里即使出现 {{categories}} 也不会被替换。
    func renderPrompt(recognizedText: String) -> String {
        let truncated = String(recognizedText.prefix(maxOCRCharacters))
        return prompt
            .replacingOccurrences(
                of: Self.categoriesPlaceholder,
                with: categories.map { "- \($0.name)：\($0.description)" }.joined(separator: "\n")
            )
            .replacingOccurrences(of: Self.ocrPlaceholder, with: truncated)
    }

    /// 把模型给的名字变成可直接用作文件名的字符串（不含扩展名）；净化后什么都不剩时为 nil。
    /// 去掉 `/`（路径分隔符）、`:`（Finder 显示为 `/`）、换行等控制字符，
    /// 以及开头的 `.`（否则改名后成了隐藏文件），首尾去空白后截断。
    func fileName(from raw: String) -> String? {
        let kept = raw.unicodeScalars.filter { scalar in
            scalar != "/" && scalar != ":" && scalar.properties.generalCategory != .control
        }
        // ". 名字" 这类点和空格交替的开头要一起去掉，所以按字符逐个丢弃，而不是先去点再去空白。
        let leadingStripped = String(String.UnicodeScalarView(kept)).drop { $0 == "." || $0.isWhitespace }
        // 截断可能在末尾留下空格，所以截断后再去一次。
        let name = String(leadingStripped.prefix(maxNameLength)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}
