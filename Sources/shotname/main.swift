import Foundation
import ScreenshotNaming

/// 配置文件结构：naming 交给起名，filing 交给归档，report 只有试跑报告用。
struct ConfigFile: Decodable {
    let naming: NamingConfig
    let filing: FilingConfig
    let report: ReportConfig

    init(contentsOf url: URL) throws {
        self = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}

struct ReportConfig: Decodable {
    /// 报告里缩略图的最大宽度（像素）；原图更窄时不放大。
    let thumbnailWidth: Int
}

/// 一张截图的试跑结果。未起名是报告里的数据，不中断整批。
struct DryRunResult {
    let image: URL
    let outcome: NamingOutcome
    let seconds: Double
}

struct UsageError: Error, CustomStringConvertible {
    var description = """
    用法：
      shotname dry-run --config <config.json> --out <report.html> <图片路径>...
      shotname watch --config <config.json>
      shotname undo --config <config.json>
    """
}

struct DryRunArguments {
    let config: URL
    let out: URL
    let images: [URL]

    init(_ arguments: ArraySlice<String>) throws {
        var config: URL?
        var out: URL?
        var images: [URL] = []
        var rest = arguments
        while let argument = rest.popFirst() {
            switch argument {
            case "--config":
                guard let value = rest.popFirst() else { throw UsageError() }
                config = URL(filePath: value)
            case "--out":
                guard let value = rest.popFirst() else { throw UsageError() }
                out = URL(filePath: value)
            default:
                images.append(URL(filePath: argument))
            }
        }
        guard let config, let out, !images.isEmpty else { throw UsageError() }
        // 报告是唯一的写入；不允许它落在任何一张源图上。
        guard !images.contains(where: { $0.standardizedFileURL == out.standardizedFileURL }) else {
            throw UsageError(description: "--out 不能指向源图片：\(out.path)")
        }
        self.config = config
        self.out = out
        self.images = images
    }
}

/// watch、undo 只接受 `--config <路径>`。
func configArgument(_ arguments: ArraySlice<String>) throws -> URL {
    guard arguments.count == 2, arguments.first == "--config" else { throw UsageError() }
    return URL(filePath: arguments.last!)
}

/// 起名的环境错误（模型服务不可用）直接抛出、让整次试跑失败：服务不可用时继续跑没有意义。
func runDryRun(_ arguments: DryRunArguments) async throws {
    let configFile = try ConfigFile(contentsOf: arguments.config)
    let namer = ScreenshotNamer(config: configFile.naming)

    // 本地模型单并发，逐张顺序处理。
    var results: [DryRunResult] = []
    for image in arguments.images {
        let start = ContinuousClock.now
        let outcome = try await namer.name(image)
        let seconds = (ContinuousClock.now - start).seconds
        results.append(DryRunResult(image: image, outcome: outcome, seconds: seconds))
        switch outcome {
        case .named(let suggestion):
            print("\(image.lastPathComponent) → \(suggestion.name) [\(suggestion.category)] \(suggestion.recognizedText.count)字 \(String(format: "%.2f", seconds))秒")
        case .unnameable(let reason):
            print("\(image.lastPathComponent) ✗ \(reason)")
        }
    }

    let html = renderReport(results, config: configFile.report)
    try FileManager.default.createDirectory(at: arguments.out.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(html.utf8).write(to: arguments.out)
    print("报告已写出：\(arguments.out.path)")
}

/// 直接写文件描述符、不经缓冲：watch 长期运行，输出被重定向到文件时也要每行立即可见。
func printLine(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

func runWatch(config: URL) async throws {
    let configFile = try ConfigFile(contentsOf: config)
    let namer = ScreenshotNamer(config: configFile.naming)
    let filer = ScreenshotFiler(config: configFile.filing)

    let watching = Task {
        try await filer.watch(name: namer.name, onArrival: { image in
            // 到达回调在起名之前、文件还在收件箱时同步调用，所以此刻读得到它的修改时间。
            let modified = try image.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
            try copyImageToPasteboard(image)
            printLine("已复制到剪贴板：\(image.lastPathComponent)（截图后 \(String(format: "%.1f", Date().timeIntervalSince(modified))) 秒）")
        }) { event in
            switch event {
            case .named(let original, let destination):
                printLine("\(original.lastPathComponent) → \(destination.deletingLastPathComponent().lastPathComponent)/\(destination.lastPathComponent)")
            case .unnamed(let original, _, let reason):
                printLine("\(original.lastPathComponent) → 未起名：\(reason)")
            case .failed(let error):
                printLine("错误：\(error)")
            }
        }
    }
    // 收到 SIGINT/SIGTERM 时取消 watch，让它关掉目录监视后正常返回，进程以 0 退出。
    let signalSources = [SIGINT, SIGTERM].map { signalNumber in
        signal(signalNumber, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: signalNumber)
        source.setEventHandler { watching.cancel() }
        source.resume()
        return source
    }
    try await watching.value
    // 信号源必须活到 watch 结束，否则提前释放后信号不再被处理。
    withExtendedLifetime(signalSources) {}
}

func runUndo(config: URL) throws {
    let configFile = try ConfigFile(contentsOf: config)
    let filer = ScreenshotFiler(config: configFile.filing)
    let results = try filer.restoreAll()
    var occupied = 0
    for result in results {
        switch result {
        case .restored(let from, let to):
            printLine("已放回：\(from.path) → \(to.path)")
        case .originalOccupied(let file, let original):
            occupied += 1
            printLine("未放回（原路径已被占用）：\(file.path) → \(original.path)")
        }
    }
    printLine("共 \(results.count) 个：已放回 \(results.count - occupied)，未放回 \(occupied)")
}

extension Duration {
    var seconds: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) + Double(attoseconds) / 1e18
    }
}

do {
    let arguments = CommandLine.arguments.dropFirst()
    switch arguments.first {
    case "dry-run": try await runDryRun(DryRunArguments(arguments.dropFirst()))
    case "watch": try await runWatch(config: configArgument(arguments.dropFirst()))
    case "undo": try runUndo(config: configArgument(arguments.dropFirst()))
    default: throw UsageError()
    }
} catch let error as UsageError {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(2)
} catch {
    FileHandle.standardError.write(Data("错误：\(error)\n".utf8))
    exit(1)
}
