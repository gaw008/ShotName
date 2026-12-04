import Darwin
import Foundation
import UniformTypeIdentifiers

public struct FilingConfig: Codable, Sendable {
    /// 收件箱文件夹，支持 ~。
    public var inbox: String
    /// 资料库根目录，支持 ~。必须与收件箱在同一个卷上：移动靠原子重命名，跨卷会直接报错。
    public var libraryRoot: String
    /// 起不了名的截图放进 libraryRoot 下的这个子文件夹，保留原文件名。
    public var unnamedFolder: String
    /// 文件最后修改时间距今不足这么多秒，视为还在写入，本轮跳过。
    public var settleSeconds: Double
}

public enum FilingEvent: Sendable {
    /// 起了名并归档。destination 是资料库里的最终路径，形如 `分类/名字.png`，重名时带序号。
    case named(original: URL, destination: URL)
    /// 起不了名，原名移入未起名文件夹（重名时带序号）。
    case unnamed(original: URL, destination: URL, reason: String)
    /// 一遍处理在此中止；出错的文件及排在它后面的文件留在收件箱，等下一次触发。
    case failed(any Error)
}

public enum RestoreResult: Sendable {
    case restored(from: URL, to: URL)
    /// 原路径已被别的文件占用：不覆盖，文件留在资料库原处并保留扩展属性，腾出原路径后可再次撤销。
    case originalOccupied(file: URL, original: URL)
}

/// 系统调用失败。
struct FileSystemError: Error, CustomStringConvertible {
    let operation: String
    let code: Int32

    var description: String { "\(operation)失败：\(String(cString: strerror(code)))" }
}

/// 处理收件箱里某个文件时出错。
struct FilingFailure: Error, CustomStringConvertible {
    let image: URL
    let underlying: any Error

    var description: String { "\(image.lastPathComponent)：\(underlying)" }
}

/// 把收件箱里写完的截图起名后移入资料库，并能整体撤销。
///
/// 收件箱本身就是待处理队列：不另存处理记录，每个文件的原路径记在它自己的扩展属性上。
/// 正确性不靠锁，而靠两条：移动一律是"目标已存在则失败"的原子重命名，所以不会覆盖；
/// 源文件不见了就当已被别人处理完，所以多个实例或重复执行都不会重复归档。
public struct ScreenshotFiler: Sendable {
    private let inbox: URL
    private let libraryRoot: URL
    private let unnamedFolder: String
    private let settleSeconds: Double

    public init(config: FilingConfig) {
        inbox = URL(filePath: NSString(string: config.inbox).expandingTildeInPath, directoryHint: .isDirectory)
        libraryRoot = URL(filePath: NSString(string: config.libraryRoot).expandingTildeInPath, directoryHint: .isDirectory)
        unnamedFolder = config.unnamedFolder
        settleSeconds = config.settleSeconds
    }

    /// 持续运行：启动时先处理收件箱里已有的文件，之后每当收件箱有变化就再处理。每处理一个文件回调一次 onEvent。
    ///
    /// name：给一张图起名的函数。生产环境传 ScreenshotNamer.name，测试传桩函数。
    /// onArrival：每一遍起名之前，若本遍有新"到达"（第一次被认定写完）的图片，以最后修改时间最新的那张调用一次。
    /// watch 启动时已经写完的文件不算到达；同一个文件只算到达一次（起名失败留在收件箱的不会再回调）。
    /// 到达回调抛错时通过 onEvent 报告 `.failed`，这一遍照常起名归档。
    ///
    /// 某一遍出错时通过 onEvent 报告 `.failed`，然后继续等下一次触发，不自动重试。
    /// 只在收件箱无法监视（如不存在）时抛错；所在任务被取消时正常返回。
    public func watch(
        name: @escaping @Sendable (URL) async throws -> NamingOutcome,
        onArrival: @escaping @Sendable (URL) throws -> Void,
        onEvent: @escaping @Sendable (FilingEvent) -> Void
    ) async throws {
        // 用 DispatchSource 监视目录的 .write：目录里增、删、改名都会触发，正好对应"收件箱有变化"。
        // 文件内容被原地改写不触发，所以"还在写入"的文件靠下面的定时复查再看一次。
        let descriptor = open(inbox.path, O_EVTONLY)
        guard descriptor >= 0 else { throw FileSystemError(operation: "监视收件箱 \(inbox.path) ", code: errno) }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write)
        // 缓冲只留一个：处理期间来的多次触发合并成"处理完再来一遍"，各遍天然串行。
        let (triggers, trigger) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        source.setEventHandler { trigger.yield() }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        defer { source.cancel() }

        // 上一遍认定写完的文件路径。只保留仍在收件箱且仍写完的，所以不会无限增长；
        // 文件被移走后同一路径再出现新文件，会重新算作到达。只在本次运行的内存里，不落盘。
        var arrived: Set<String> = []
        var isStartupPass = true
        var recheck: Task<Void, Never>?
        defer { recheck?.cancel() }
        trigger.yield()
        for await _ in triggers {
            recheck?.cancel()
            let nextCheck: Date?
            do {
                nextCheck = try await processInbox(name: name, onEvent: onEvent) { settled in
                    let newcomers = settled.filter { !arrived.contains($0.url.path) }
                    arrived = Set(settled.map(\.url.path))
                    // 按修改时间而不是文件名挑：系统截图名是 12 小时制，"9.59 PM" 排在 "10.01 PM" 后面。
                    guard !isStartupPass, let newest = newcomers.max(by: { $0.modified < $1.modified }) else { return }
                    do {
                        try onArrival(newest.url)
                    } catch {
                        onEvent(.failed(FilingFailure(image: newest.url, underlying: error)))
                    }
                }
            } catch {
                onEvent(.failed(error))
                isStartupPass = false
                continue
            }
            isStartupPass = false
            if let nextCheck {
                recheck = Task {
                    do {
                        try await Task.sleep(for: .seconds(max(0, nextCheck.timeIntervalSinceNow)))
                    } catch {
                        return  // 被新一遍处理或 watch 退出取消
                    }
                    trigger.yield()
                }
            }
        }
    }

    /// 处理收件箱一遍：先挑出所有已写完的图片交给 beforeNaming，再按文件名顺序逐个起名归档。
    /// 返回本遍因"还在写入"而跳过的文件里最早可以处理的时刻；没有跳过任何文件时为 nil。
    /// 起名函数或文件系统出错时立即抛出：之前的文件已归档，出错的和之后的文件原样留在收件箱。
    func processInbox(
        name: (URL) async throws -> NamingOutcome,
        onEvent: (FilingEvent) -> Void,
        beforeNaming: ([ImageFile]) -> Void = { _ in }
    ) async throws -> Date? {
        var settled: [ImageFile] = []
        var nextCheck: Date?
        for image in try imageFiles(in: inbox) {
            let settledAt = image.modified.addingTimeInterval(settleSeconds)
            guard settledAt <= Date() else {
                nextCheck = min(nextCheck ?? settledAt, settledAt)
                continue
            }
            settled.append(image)
        }
        beforeNaming(settled)
        for image in settled {
            do {
                if let event = try await fileImage(image.url, name: name) { onEvent(event) }
            } catch {
                throw FilingFailure(image: image.url, underlying: error)
            }
        }
        return nextCheck
    }

    /// 起名并移入资料库。源文件中途不见了返回 nil。
    private func fileImage(_ file: URL, name: (URL) async throws -> NamingOutcome) async throws -> FilingEvent? {
        let outcome = try await name(file)
        // 先记原路径再移动：崩在两步之间时文件仍在收件箱，下一遍会用同一个值覆盖属性，无害。
        guard try OriginalPath.write(file.path, to: file) else { return nil }
        let fileName = file.lastPathComponent as NSString
        switch outcome {
        case .named(let suggestion):
            guard let destination = try moveWithoutOverwriting(
                file, into: libraryRoot.appending(path: suggestion.category, directoryHint: .isDirectory),
                baseName: suggestion.name, pathExtension: fileName.pathExtension.lowercased()
            ) else { return nil }
            return .named(original: file, destination: destination)
        case .unnameable(let reason):
            guard let destination = try moveWithoutOverwriting(
                file, into: libraryRoot.appending(path: unnamedFolder, directoryHint: .isDirectory),
                baseName: fileName.deletingPathExtension, pathExtension: fileName.pathExtension
            ) else { return nil }
            return .unnamed(original: file, destination: destination, reason: reason)
        }
    }

    /// 移到 `directory/baseName.ext`；已被占用则依次试 `baseName 2.ext`、`baseName 3.ext`……，绝不覆盖。
    /// 返回最终路径；源文件已不在时返回 nil。
    private func moveWithoutOverwriting(_ file: URL, into directory: URL, baseName: String, pathExtension: String) throws -> URL? {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var number = 1
        while true {
            let candidateName = number == 1 ? baseName : "\(baseName) \(number)"
            let candidate = directory.appending(path: "\(candidateName).\(pathExtension)")
            switch try renameExclusively(file, to: candidate) {
            case .moved: return candidate
            case .destinationExists: number += 1
            // 目标目录刚被删掉也会得到 ENOENT；那时文件仍在收件箱，下一遍会重新处理，不会丢。
            case .sourceMissing: return nil
            }
        }
    }

    /// 收件箱顶层和资料库各分类文件夹里的图片，按最后修改时间从新到旧取前 limit 张。
    ///
    /// 只看资料库下一层的分类文件夹（本工具只往那里放文件）；资料库根目录顶层的文件、分类文件夹里更深层的文件、
    /// 以 `.` 开头的文件夹都不算。资料库还不存在等同于资料库为空；收件箱不存在则抛错（watch 同样要求它存在）。
    /// 文件在列目录之后被移走（例如刚被 watch 归档）就当它不在，不算错误；被移走的文件会在新位置出现在下一次查询里。
    public func recentScreenshots(limit: Int) throws -> [RecentScreenshot] {
        var found = try imageFiles(in: inbox).map { RecentScreenshot(url: $0.url, modified: $0.modified, category: nil) }
        for category in try categoryFolders() {
            found += try imageFiles(in: libraryRoot.appending(path: category, directoryHint: .isDirectory))
                .map { RecentScreenshot(url: $0.url, modified: $0.modified, category: category) }
        }
        // 修改时间相同时按路径排，保证结果稳定。
        return Array(found.sorted { ($0.modified, $1.url.path) > ($1.modified, $0.url.path) }.prefix(limit))
    }

    /// 资料库下一层、不以 `.` 开头的文件夹名。资料库不存在时为空：刚装好、还没归档过任何截图就是这个状态。
    private func categoryFolders() throws -> [String] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: libraryRoot.path)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        return try names.filter { name in
            guard !name.hasPrefix(".") else { return false }
            return try entryStatus(libraryRoot.appending(path: name))?.isDirectory == true
        }
    }

    /// 把资料库里所有由本工具移动过的文件放回原路径、恢复原名。
    /// 应在 watch 停止后调用，否则放回收件箱的文件会被再次归档。
    public func restoreAll() throws -> [RestoreResult] {
        var results: [RestoreResult] = []
        for subpath in try FileManager.default.subpathsOfDirectory(atPath: libraryRoot.path).sorted() {
            let file = libraryRoot.appending(path: subpath)
            guard let originalPath = try OriginalPath.read(from: file) else { continue }
            let original = URL(filePath: originalPath)
            try FileManager.default.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
            switch try renameExclusively(file, to: original) {
            case .moved:
                try OriginalPath.remove(from: original)
                results.append(.restored(from: file, to: original))
            case .destinationExists:
                results.append(.originalOccupied(file: file, original: original))
            case .sourceMissing:
                throw FileSystemError(operation: "放回 \(file.path) ", code: ENOENT)
            }
        }
        return results
    }
}

/// 最近的一张截图。
public struct RecentScreenshot: Sendable, Hashable {
    public let url: URL
    public let modified: Date
    /// 所在的资料库分类文件夹名；nil 表示还在收件箱、尚未归档。
    public let category: String?
}

/// 目录里一个符合"截图"规则的文件。
struct ImageFile {
    let url: URL
    let modified: Date
}

/// directory 顶层算作截图的文件，按文件名排序。归档和"最近截图"共用这一条规则：
/// 名字不以 `.` 开头、扩展名对应的类型属于图片、本身是普通文件（不跟随符号链接）。
/// 类型只按扩展名判定、不读内容，因为收件箱里的文件可能还没写完。
/// 列目录之后被移走的文件直接略过：它已被别人处理，不是错误。
func imageFiles(in directory: URL) throws -> [ImageFile] {
    var images: [ImageFile] = []
    for fileName in try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    where !fileName.hasPrefix(".") && UTType(filenameExtension: (fileName as NSString).pathExtension)?.conforms(to: .image) == true {
        let file = directory.appending(path: fileName)
        guard let status = try entryStatus(file), status.isRegularFile else { continue }
        images.append(ImageFile(url: file, modified: status.modified))
    }
    return images
}

/// lstat 的结果里本工具关心的部分。
private struct EntryStatus {
    let isRegularFile: Bool
    let isDirectory: Bool
    let modified: Date
}

/// 不跟随符号链接读取目录项信息；目录项已不存在时返回 nil。
private func entryStatus(_ url: URL) throws -> EntryStatus? {
    var status = stat()
    guard lstat(url.path, &status) == 0 else {
        guard errno == ENOENT else { throw FileSystemError(operation: "读取文件信息 \(url.path) ", code: errno) }
        return nil
    }
    return EntryStatus(
        isRegularFile: status.st_mode & S_IFMT == S_IFREG,
        isDirectory: status.st_mode & S_IFMT == S_IFDIR,
        modified: Date(timeIntervalSince1970: Double(status.st_mtimespec.tv_sec) + Double(status.st_mtimespec.tv_nsec) / 1e9)
    )
}

private enum RenameResult {
    case moved
    case destinationExists
    case sourceMissing
}

/// 原子重命名，目标已存在则失败而不覆盖。不做"先查再移"：两步之间别人可能已写入目标。
/// 跨卷（EXDEV）等其他错误直接抛出，不做复制再删除。
private func renameExclusively(_ source: URL, to destination: URL) throws -> RenameResult {
    guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) != 0 else { return .moved }
    switch errno {
    case EEXIST: return .destinationExists
    case ENOENT: return .sourceMissing
    case let code: throw FileSystemError(operation: "移动 \(source.path) → \(destination.path) ", code: code)
    }
}

/// 记在文件自身扩展属性上的原始绝对路径（UTF-8）。这是撤销的唯一依据。
enum OriginalPath {
    /// `#S` 声明该属性可同步（XATTR_FLAG_SYNCABLE，见 <xattr_flags.h>）：
    /// 不带它时，按 XATTR_OPERATION_INTENT_SYNC（如 iCloud）同步会丢掉这个属性。
    static let attributeName = "com.shotname.original-path#S"

    /// 文件已不在时返回 false。
    static func write(_ path: String, to file: URL) throws -> Bool {
        let value = Array(path.utf8)
        guard setxattr(file.path, attributeName, value, value.count, 0, XATTR_NOFOLLOW) != 0 else { return true }
        guard errno == ENOENT else { throw FileSystemError(operation: "写扩展属性 \(file.path) ", code: errno) }
        return false
    }

    /// 没有这个属性时返回 nil。
    static func read(from file: URL) throws -> String? {
        let size = getxattr(file.path, attributeName, nil, 0, 0, XATTR_NOFOLLOW)
        guard size >= 0 else {
            guard errno == ENOATTR else { throw FileSystemError(operation: "读扩展属性 \(file.path) ", code: errno) }
            return nil
        }
        var value = [UInt8](repeating: 0, count: size)
        guard getxattr(file.path, attributeName, &value, size, 0, XATTR_NOFOLLOW) == size else {
            throw FileSystemError(operation: "读扩展属性 \(file.path) ", code: errno)
        }
        return String(decoding: value, as: UTF8.self)
    }

    static func remove(from file: URL) throws {
        guard removexattr(file.path, attributeName, XATTR_NOFOLLOW) == 0 else {
            throw FileSystemError(operation: "删除扩展属性 \(file.path) ", code: errno)
        }
    }
}
