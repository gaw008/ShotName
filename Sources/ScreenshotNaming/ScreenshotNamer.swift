import Foundation
import Vision

public struct Suggestion: Sendable {
    /// 可直接用作文件名（不含扩展名）：已去掉非法字符并截断。
    public let name: String
    public let category: String
    /// 文字识别的完整结果（未截断）。
    public let recognizedText: String
}

public enum NamingOutcome: Sendable {
    case named(Suggestion)
    /// 这张图起不了名，原因是给人看的一句话。
    /// 同类原因的文字完全相同（不含逐张变化的数字），可直接用来分组。
    case unnameable(reason: String)
}

/// 环境问题：模型服务不可用或配置不对。与"这张图起不了名"不同，换一张图也会同样失败。
public enum NamingError: Error, CustomStringConvertible {
    /// requestOptions 里出现了由库负责的字段。
    case reservedRequestOption(String)
    /// 连不上模型服务（未启动、端口不对、请求超时等）。
    case serviceUnreachable(URLError)
    case httpStatus(Int, body: String)
    /// 模型服务返回了 200，但没有任何候选回答。
    case noChoices

    public var description: String {
        switch self {
        case .reservedRequestOption(let key): "requestOptions 不能包含由程序生成的字段：\(key)"
        // URLError 自带的描述是多行的 userInfo 转储，这里只取人能读的一句，保证一个错误一行。
        case .serviceUnreachable(let error):
            "连不上模型服务 \(error.failureURLString ?? "")：\(error.localizedDescription)"
        case .httpStatus(let status, let body): "模型服务返回 HTTP \(status)：\(body)"
        case .noChoices: "模型服务的回答里没有 choices"
        }
    }
}

public struct ScreenshotNamer: Sendable {
    private let config: NamingConfig

    public init(config: NamingConfig) {
        self.config = config
    }

    /// 只读取图片，不修改它。
    /// 起不了名（文字太少、图片读不了、模型给不出可用名字）返回 `.unnameable`；
    /// 文字太少时不请求模型。只有环境问题（模型服务连不上、非 200、配置不对）才抛错。
    public func name(_ image: URL) async throws -> NamingOutcome {
        let recognizedText: String
        do {
            recognizedText = try recognizeText(in: image)
        } catch {
            // Vision 只在图片本身无法处理时报错（如 2×4 像素、文件不是有效图片），属于这张图的问题。
            return .unnameable(reason: "图片读不了：\(error.localizedDescription)")
        }
        guard recognizedText.count >= config.minRecognizedCharacters else {
            return .unnameable(reason: "文字太少（不足 \(config.minRecognizedCharacters) 字），无法根据文字起名")
        }
        guard let answer = try await askModel(prompt: config.renderPrompt(recognizedText: recognizedText)) else {
            return .unnameable(reason: "模型回答被 max_tokens 截断")
        }
        guard let name = config.fileName(from: answer.name) else {
            return .unnameable(reason: "模型给出的名字净化后为空")
        }
        return .named(Suggestion(name: name, category: answer.category, recognizedText: recognizedText))
    }

    private func recognizeText(in image: URL) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = config.ocrLanguages
        try VNImageRequestHandler(url: image).perform([request])
        // perform 成功返回后 results 一定已赋值；nil 只出现在请求从未执行时。
        return request.results!
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }

    /// 模型按 json_schema 约束输出的结构；字段名与下面 schema 一致。
    private struct ModelAnswer: Decodable {
        let name: String
        let category: String
    }

    /// 由服务端按 schema 约束生成，拿到回答后无需再校验：
    /// category 用 enum 限定为配置里的分类名；name 用 maxLength 限定长度（llama-server 已实测执行）。
    private var answerFormat: JSONValue {
        .object([
            "type": .string("json_schema"),
            "json_schema": .object([
                "name": .string("suggestion"),
                "strict": .bool(true),
                "schema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "name": .object([
                            "type": .string("string"),
                            "maxLength": .number(Double(config.maxNameLength)),
                        ]),
                        "category": .object([
                            "type": .string("string"),
                            "enum": .array(config.categories.map { .string($0.name) }),
                        ]),
                    ]),
                    "required": .array([.string("name"), .string("category")]),
                    "additionalProperties": .bool(false),
                ]),
            ]),
        ])
    }

    private struct ChatCompletion: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String
            }
            let message: Message
            let finishReason: String

            enum CodingKeys: String, CodingKey {
                case message
                case finishReason = "finish_reason"
            }
        }
        let choices: [Choice]
    }

    /// 返回 nil 表示回答因达到 max_tokens 而结束（finish_reason 为 length），JSON 不完整。
    private func askModel(prompt: String) async throws -> ModelAnswer? {
        var body: [String: JSONValue] = [
            "model": .string(config.model),
            "messages": .array([.object(["role": .string("user"), "content": .string(prompt)])]),
            "response_format": answerFormat,
        ]
        for (key, value) in config.requestOptions {
            guard body[key] == nil else { throw NamingError.reservedRequestOption(key) }
            body[key] = value
        }

        var request = URLRequest(url: config.endpoint.appending(path: "v1/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let error as URLError {
            throw NamingError.serviceUnreachable(error)
        }
        let status = (response as! HTTPURLResponse).statusCode
        guard status == 200 else {
            throw NamingError.httpStatus(status, body: String(decoding: data, as: UTF8.self))
        }
        let completion = try JSONDecoder().decode(ChatCompletion.self, from: data)
        guard let choice = completion.choices.first else { throw NamingError.noChoices }
        guard choice.finishReason != "length" else { return nil }
        return try JSONDecoder().decode(ModelAnswer.self, from: Data(choice.message.content.utf8))
    }
}
