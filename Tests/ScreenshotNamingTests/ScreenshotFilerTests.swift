import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ScreenshotNaming

/// 每个用例一个独立的临时目录，收件箱和资料库都在里面（同卷）。
private struct Sandbox: ~Copyable {
    let root = FileManager.default.temporaryDirectory.appending(path: "filer-\(UUID().uuidString)", directoryHint: .isDirectory)
    var inbox: URL { root.appending(path: "收件箱", directoryHint: .isDirectory) }
    var library: URL { root.appending(path: "资料库", directoryHint: .isDirectory) }

    init() throws {
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func config(settleSeconds: Double = 0) -> FilingConfig {
        FilingConfig(inbox: inbox.path, libraryRoot: library.path, unnamedFolder: "未起名", settleSeconds: settleSeconds)
    }

    /// 在收件箱放一个内容唯一的文件，返回其内容。桩起名函数不读内容，所以不必是真图片。
    @discardableResult
    func put(_ name: String, in directory: URL? = nil) throws -> Data {
        let data = Data(UUID().uuidString.utf8)
        try data.write(to: (directory ?? inbox).appending(path: name))
        return data
    }

    /// 资料库里所有普通文件的相对路径 → 内容。
    func libraryContents() throws -> [String: Data] {
        guard FileManager.default.fileExists(atPath: library.path) else { return [:] }
        var result: [String: Data] = [:]
        for subpath in try FileManager.default.subpathsOfDirectory(atPath: library.path) {
            let url = library.appending(path: subpath)
            guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile! else { continue }
            result[subpath] = try Data(contentsOf: url)
        }
        return result
    }

    func inboxNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: inbox.path).sorted()
    }
}

private func named(_ name: String, _ category: String = "聊天记录") -> NamingOutcome {
    .named(Suggestion(name: name, category: category, recognizedText: ""))
}

/// 按文件名查表的桩起名函数。
private func stub(_ table: [String: NamingOutcome]) -> @Sendable (URL) async throws -> NamingOutcome {
    { url in table[url.lastPathComponent]! }
}

private struct ModelDown: Error {}

/// 测试里跨任务共享的可变值。
private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func withValue<T>(_ body: (inout Value) -> T) -> T { lock.withLock { body(&value) } }
}

private typealias Namer = @Sendable (URL) async throws -> NamingOutcome

private func pass(_ filer: ScreenshotFiler, _ name: Namer) async throws -> (events: [FilingEvent], nextCheck: Date?) {
    var events: [FilingEvent] = []
    let nextCheck = try await filer.processInbox(name: name, onEvent: { events.append($0) })
    return (events, nextCheck)
}

/// 轮询直到条件成立或超时；watch 是异步触发的，只能这样等。
private func waitUntil(timeout: Duration = .seconds(5), _ condition: () throws -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if try condition() { return true }
        try await Task.sleep(for: .milliseconds(20))
    }
    return try condition()
}

@Suite("归档")
struct FilingTests {
    @Test func 起了名的文件移到分类文件夹_内容不变_扩展属性是原路径_扩展名转小写() async throws {
        let box = try Sandbox()
        let data = try box.put("Shot.PNG")
        let filer = ScreenshotFiler(config: box.config())
        let name: Namer = stub(["Shot.PNG": named("微信-张三转账")])

        let (events, nextCheck) = try await pass(filer, name)

        #expect(try box.libraryContents() == ["聊天记录/微信-张三转账.png": data])
        #expect(try box.inboxNames().isEmpty)
        let destination = box.library.appending(path: "聊天记录/微信-张三转账.png")
        #expect(try OriginalPath.read(from: destination) == box.inbox.appending(path: "Shot.PNG").path)
        guard case .named(let original, let reported) = events.only else { Issue.record("事件不对：\(events)"); return }
        #expect(original.lastPathComponent == "Shot.PNG")
        #expect(reported.path == destination.path)
        #expect(nextCheck == nil)
    }

    @Test func 三张图同名依次加序号_都保留() async throws {
        let box = try Sandbox()
        let a = try box.put("a.png"), b = try box.put("b.png"), c = try box.put("c.png")
        let filer = ScreenshotFiler(config: box.config())
        let name: Namer = stub(["a.png": named("同名"), "b.png": named("同名"), "c.png": named("同名")])

        _ = try await pass(filer, name)

        #expect(try box.libraryContents() == ["聊天记录/同名.png": a, "聊天记录/同名 2.png": b, "聊天记录/同名 3.png": c])
    }

    @Test func 目标位置已有无关文件时不覆盖() async throws {
        let box = try Sandbox()
        let category = box.library.appending(path: "聊天记录", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: category, withIntermediateDirectories: true)
        let existing = try box.put("同名.png", in: category)
        let new = try box.put("a.png")
        let filer = ScreenshotFiler(config: box.config())
        let name: Namer = stub(["a.png": named("同名")])

        _ = try await pass(filer, name)

        #expect(try box.libraryContents() == ["聊天记录/同名.png": existing, "聊天记录/同名 2.png": new])
    }

    @Test func 起不了名的文件以原名进未起名文件夹() async throws {
        let box = try Sandbox()
        let data = try box.put("Screenshot 1.png")
        let filer = ScreenshotFiler(config: box.config())
        let name: Namer = stub(["Screenshot 1.png": .unnameable(reason: "文字太少")])

        let (events, _) = try await pass(filer, name)

        #expect(try box.libraryContents() == ["未起名/Screenshot 1.png": data])
        #expect(try OriginalPath.read(from: box.library.appending(path: "未起名/Screenshot 1.png")) == box.inbox.appending(path: "Screenshot 1.png").path)
        guard case .unnamed(_, _, let reason) = events.only else { Issue.record("事件不对：\(events)"); return }
        #expect(reason == "文字太少")
    }

    @Test func 起名函数抛错_出错的文件及之后的留在收件箱_之前的已归档() async throws {
        let box = try Sandbox()
        let a = try box.put("a.png"), b = try box.put("b.png"), c = try box.put("c.png")
        let filer = ScreenshotFiler(config: box.config())
        let name: Namer = { url in
            guard url.lastPathComponent != "b.png" else { throw ModelDown() }
            return named(url.deletingPathExtension().lastPathComponent)
        }

        var events: [FilingEvent] = []
        let error = await #expect(throws: FilingFailure.self) { try await filer.processInbox(name: name, onEvent: { events.append($0) }) }

        #expect(error?.image.lastPathComponent == "b.png")
        #expect(error?.underlying is ModelDown)
        #expect(events.count == 1)
        #expect(try box.libraryContents() == ["聊天记录/a.png": a])
        #expect(try box.inboxNames() == ["b.png", "c.png"])
        #expect(try Data(contentsOf: box.inbox.appending(path: "b.png")) == b)
        #expect(try Data(contentsOf: box.inbox.appending(path: "c.png")) == c)
    }

    @Test func 再处理一遍是空操作() async throws {
        let box = try Sandbox()
        try box.put("a.png")
        let filer = ScreenshotFiler(config: box.config())
        let name: Namer = stub(["a.png": named("名字")])
        _ = try await pass(filer, name)
        let before = try box.libraryContents()

        let (events, nextCheck) = try await pass(filer, name)

        #expect(events.isEmpty)
        #expect(nextCheck == nil)
        #expect(try box.libraryContents() == before)
    }

    /// 上次写了扩展属性但没来得及移动就崩了：按普通文件处理，属性被改写为当前原路径。
    @Test func 已带扩展属性的收件箱文件正常处理() async throws {
        let box = try Sandbox()
        let data = try box.put("a.png")
        #expect(try OriginalPath.write("/旧的/路径.png", to: box.inbox.appending(path: "a.png")))
        let filer = ScreenshotFiler(config: box.config())
        let name: Namer = stub(["a.png": named("名字")])

        _ = try await pass(filer, name)

        #expect(try box.libraryContents() == ["聊天记录/名字.png": data])
        #expect(try OriginalPath.read(from: box.library.appending(path: "聊天记录/名字.png")) == box.inbox.appending(path: "a.png").path)
    }

    @Test func 源文件在起名期间被拿走不算错误() async throws {
        let box = try Sandbox()
        try box.put("a.png")
        let filer = ScreenshotFiler(config: box.config())
        let name: Namer = { url in
            try FileManager.default.removeItem(at: url)
            return named("名字")
        }

        let (events, _) = try await pass(filer, name)

        #expect(events.isEmpty)
        #expect(try box.libraryContents().isEmpty)
    }

    @Test func 太新的文件本轮跳过_settleSeconds设小后被处理() async throws {
        let box = try Sandbox()
        let data = try box.put("a.png")
        let modified = try box.inbox.appending(path: "a.png").resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!

        let (events, nextCheck) = try await pass(ScreenshotFiler(config: box.config(settleSeconds: 60)), stub(["a.png": named("名字")]))

        #expect(events.isEmpty)
        #expect(try box.inboxNames() == ["a.png"])
        // 下次可处理的时刻 = 最后修改时间 + settleSeconds
        #expect(abs(nextCheck!.timeIntervalSince(modified) - 60) < 0.01)

        _ = try await pass(ScreenshotFiler(config: box.config(settleSeconds: 0)), stub(["a.png": named("名字")]))
        #expect(try box.libraryContents() == ["聊天记录/名字.png": data])
    }

    @Test func 隐藏文件_非图片_子文件夹及其内容不被碰() async throws {
        let box = try Sandbox()
        let subfolder = box.inbox.appending(path: "子文件夹.png", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
        try box.put("里面.png", in: subfolder)
        for name in [".DS_Store", ".隐藏.png", "录屏.mov", "说明.txt", "没有扩展名"] { try box.put(name) }
        try FileManager.default.createSymbolicLink(atPath: box.inbox.appending(path: "链接.png").path, withDestinationPath: subfolder.appending(path: "里面.png").path)
        let before = try box.inboxNames()
        let calls = Locked(0)
        let filer = ScreenshotFiler(config: box.config())
        let name: Namer = { _ in
            calls.withValue { $0 += 1 }
            return named("名字")
        }

        let (events, _) = try await pass(filer, name)

        #expect(events.isEmpty)
        #expect(calls.withValue { $0 } == 0)
        #expect(try box.inboxNames() == before)
        #expect(FileManager.default.fileExists(atPath: subfolder.appending(path: "里面.png").path))
        #expect(try box.libraryContents().isEmpty)
    }

    /// 两个 filer 同时处理同一个收件箱：不加锁，靠不覆盖的原子重命名和"源不在即已处理"保证每个文件恰好归档一次。
    @Test(arguments: 1...5) func 两个实例并发处理_每个文件恰好归档一次(round: Int) async throws {
        let box = try Sandbox()
        var originals: Set<Data> = []
        for index in 1...20 { originals.insert(try box.put("\(index).png")) }
        // 一半文件起同一个名字，逼出重名序号上的竞争。
        let name: Namer = { url in
            try await Task.sleep(for: .milliseconds(Int.random(in: 0...15)))
            let index = Int(url.deletingPathExtension().lastPathComponent)!
            return index.isMultiple(of: 2) ? named("同名") : .unnameable(reason: "文字太少")
        }
        let first = ScreenshotFiler(config: box.config())
        let second = ScreenshotFiler(config: box.config())

        async let firstEvents = pass(first, name).events
        async let secondEvents = pass(second, name).events
        let eventCount = try await firstEvents.count + secondEvents.count

        let library = try box.libraryContents()
        #expect(library.count == 20)
        #expect(Set(library.values) == originals)
        #expect(try box.inboxNames().isEmpty)
        // 被另一个实例抢先移走的文件不报事件，所以两边事件合起来也恰好 20 个。
        #expect(eventCount == 20)
    }
}

@Suite("撤销")
struct RestoreTests {
    @Test func 归档后撤销_回到原路径原名_内容不变_属性已去掉_原目录不存在时重建() async throws {
        let box = try Sandbox()
        let a = try box.put("a.png"), b = try box.put("B.PNG"), c = try box.put("c.png")
        let filer = ScreenshotFiler(config: box.config())
        let name: Namer = stub(["a.png": named("同名"), "B.PNG": named("同名", "票据支付"), "c.png": .unnameable(reason: "文字太少")])
        _ = try await pass(filer, name)
        try FileManager.default.removeItem(at: box.inbox)

        let results = try filer.restoreAll()

        #expect(results.count == 3)
        #expect(results.allSatisfy { if case .restored = $0 { true } else { false } })
        #expect(try box.inboxNames() == ["B.PNG", "a.png", "c.png"])
        for (name, data) in ["a.png": a, "B.PNG": b, "c.png": c] {
            let file = box.inbox.appending(path: name)
            #expect(try Data(contentsOf: file) == data)
            #expect(try OriginalPath.read(from: file) == nil)
        }
        #expect(try box.libraryContents().isEmpty)
    }

    @Test func 原路径被占用时不覆盖_文件留在资料库且保留属性() async throws {
        let box = try Sandbox()
        let filed = try box.put("a.png")
        let filer = ScreenshotFiler(config: box.config())
        let name: Namer = stub(["a.png": named("名字")])
        _ = try await pass(filer, name)
        let newcomer = try box.put("a.png")

        let results = try filer.restoreAll()

        guard case .originalOccupied(let file, let original) = results.only else { Issue.record("结果不对：\(results)"); return }
        #expect(file.lastPathComponent == "名字.png")
        #expect(original.path == box.inbox.appending(path: "a.png").path)
        #expect(try Data(contentsOf: box.inbox.appending(path: "a.png")) == newcomer)
        #expect(try box.libraryContents() == ["聊天记录/名字.png": filed])
        #expect(try OriginalPath.read(from: box.library.appending(path: "聊天记录/名字.png")) == original.path)
    }
}

@Suite("持续监视")
struct WatchTests {
    /// 文件一放进去就触发一次处理，那时它还太新被跳过；之后没有新的文件系统事件，
    /// 只能靠 watch 自己的定时复查把它归档。
    @Test func 太新而被跳过的文件稍后自动归档() async throws {
        let box = try Sandbox()
        let filer = ScreenshotFiler(config: box.config(settleSeconds: 0.5))
        let name: Namer = stub(["a.png": named("名字")])
        let events = Locked<[FilingEvent]>([])
        let watching = Task { try await filer.watch(name: name, onArrival: { _ in }) { event in events.withValue { $0.append(event) } } }
        defer { watching.cancel() }
        try await Task.sleep(for: .milliseconds(200))  // 让 watch 先完成启动时的那一遍
        let data = try box.put("a.png")

        let filed = try await waitUntil { try box.libraryContents() == ["聊天记录/名字.png": data] }

        #expect(filed)
        #expect(events.withValue { $0.count } == 1)
        watching.cancel()
        try await watching.value  // 取消后正常返回
    }

    @Test func 启动时处理已有文件() async throws {
        let box = try Sandbox()
        let data = try box.put("a.png")
        let filer = ScreenshotFiler(config: box.config())
        let name: Namer = stub(["a.png": named("名字")])
        let watching = Task { try await filer.watch(name: name, onArrival: { _ in }) { _ in } }
        defer { watching.cancel() }

        #expect(try await waitUntil { try box.libraryContents() == ["聊天记录/名字.png": data] })
    }

    @Test func 起名出错后报告错误并继续等待下一次触发() async throws {
        let box = try Sandbox()
        let modelUp = Locked(false)
        let filer = ScreenshotFiler(config: box.config())
        let name: Namer = { url in
            guard modelUp.withValue({ $0 }) else { throw ModelDown() }
            return named(url.deletingPathExtension().lastPathComponent)
        }
        let events = Locked<[FilingEvent]>([])
        let watching = Task { try await filer.watch(name: name, onArrival: { _ in }) { event in events.withValue { $0.append(event) } } }
        defer { watching.cancel() }
        let a = try box.put("a.png")

        #expect(try await waitUntil { events.withValue { $0.contains { if case .failed = $0 { true } else { false } } } })
        #expect(try box.inboxNames() == ["a.png"])

        modelUp.withValue { $0 = true }
        let b = try box.put("b.png")  // 新的触发
        #expect(try await waitUntil { try box.libraryContents() == ["聊天记录/a.png": a, "聊天记录/b.png": b] })
    }

    @Test func 收件箱不存在时watch直接抛错() async throws {
        let box = try Sandbox()
        try FileManager.default.removeItem(at: box.inbox)
        let filer = ScreenshotFiler(config: box.config())
        let name: Namer = stub([:])
        await #expect(throws: FileSystemError.self) { try await filer.watch(name: name, onArrival: { _ in }) { _ in } }
    }
}

private struct ClipboardDown: Error {}

/// 只记录事件里的失败。
private func failures(_ events: Locked<[FilingEvent]>) -> [any Error] {
    events.withValue { $0.compactMap { if case .failed(let error) = $0 { error } else { nil } } }
}

@Suite("新截图到达回调")
struct ArrivalTests {
    @Test func 启动前已有的文件不回调_新放入的回调恰好一次且先于起名() async throws {
        let box = try Sandbox()
        try box.put("旧.png")
        let filer = ScreenshotFiler(config: box.config())
        let log = Locked<[String]>([])
        let name: Namer = { url in
            log.withValue { $0.append("起名:\(url.lastPathComponent)") }
            return named(url.deletingPathExtension().lastPathComponent)
        }
        let watching = Task {
            try await filer.watch(name: name, onArrival: { url in log.withValue { $0.append("到达:\(url.lastPathComponent)") } }, onEvent: { _ in })
        }
        defer { watching.cancel() }
        #expect(try await waitUntil { try box.inboxNames().isEmpty })

        try box.put("新.png")
        #expect(try await waitUntil { try box.libraryContents().count == 2 })
        try await Task.sleep(for: .milliseconds(200))  // 留出时间暴露多余的回调

        #expect(log.withValue { $0 } == ["起名:旧.png", "到达:新.png", "起名:新.png"])
    }

    /// 文件名顺序与时间顺序相反（12 小时制的 "10.01" 排在 "9.59" 前面，却是较新的那张）。
    /// 先用一张卡住起名的图把这一遍挡住，两张新图在此期间放入，下一遍才会同时看到它们。
    @Test func 同一遍新到两张只回调修改时间较新的那张() async throws {
        let box = try Sandbox()
        let filer = ScreenshotFiler(config: box.config())
        let released = Locked(false)
        let blockerNaming = Locked(false)
        let name: Namer = { url in
            if url.lastPathComponent == "挡住.png" {
                blockerNaming.withValue { $0 = true }
                while !released.withValue({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
            }
            return named(url.deletingPathExtension().lastPathComponent)
        }
        let arrivals = Locked<[String]>([])
        let watching = Task {
            try await filer.watch(name: name, onArrival: { url in arrivals.withValue { $0.append(url.lastPathComponent) } }, onEvent: { _ in })
        }
        defer { watching.cancel() }
        try await Task.sleep(for: .milliseconds(200))  // 等启动那一遍做完：启动时已在的文件不算到达
        try box.put("挡住.png")
        #expect(try await waitUntil { blockerNaming.withValue { $0 } })

        let staging = box.root.appending(path: "暂存", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        for (fileName, age) in [("10.01.png", 10.0), ("9.59.png", 20.0)] {
            try box.put(fileName, in: staging)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: staging.appending(path: fileName).path)
            try FileManager.default.moveItem(at: staging.appending(path: fileName), to: box.inbox.appending(path: fileName))
        }
        released.withValue { $0 = true }
        #expect(try await waitUntil { try box.libraryContents().count == 3 })
        try await Task.sleep(for: .milliseconds(200))

        #expect(arrivals.withValue { $0 } == ["挡住.png", "10.01.png"])
    }

    @Test func 起名失败留在收件箱的文件之后各遍不再回调() async throws {
        let box = try Sandbox()
        let filer = ScreenshotFiler(config: box.config())
        let name: Namer = { url in
            guard url.lastPathComponent != "a.png" else { throw ModelDown() }
            return named(url.deletingPathExtension().lastPathComponent)
        }
        let arrivals = Locked<[String]>([])
        let events = Locked<[FilingEvent]>([])
        let watching = Task {
            try await filer.watch(name: name, onArrival: { url in arrivals.withValue { $0.append(url.lastPathComponent) } }, onEvent: { event in events.withValue { $0.append(event) } })
        }
        defer { watching.cancel() }
        try await Task.sleep(for: .milliseconds(200))  // 等启动那一遍做完：启动时已在的文件不算到达
        try box.put("a.png")
        #expect(try await waitUntil { failures(events).count == 1 })
        // 再触发两遍：一遍带来新图 b.png，一遍只是收件箱有变化（非图片文件）。
        try box.put("b.png")
        #expect(try await waitUntil { failures(events).count == 2 })
        try box.put("触发.txt")
        #expect(try await waitUntil { failures(events).count == 3 })

        #expect(arrivals.withValue { $0 } == ["a.png", "b.png"])
        #expect(try box.inboxNames() == ["a.png", "b.png", "触发.txt"])
    }

    /// 文件在 watch 启动前放入但还没写完：启动那一遍不回调，写完后的那一遍算新到达。
    @Test func 没写完的文件不回调_写完后回调() async throws {
        let box = try Sandbox()
        try box.put("a.png")
        let filer = ScreenshotFiler(config: box.config(settleSeconds: 0.6))
        let arrivals = Locked<[String]>([])
        let watching = Task {
            try await filer.watch(name: stub(["a.png": named("名字")]), onArrival: { url in arrivals.withValue { $0.append(url.lastPathComponent) } }, onEvent: { _ in })
        }
        defer { watching.cancel() }
        try await Task.sleep(for: .milliseconds(250))
        #expect(arrivals.withValue { $0 }.isEmpty)
        #expect(try box.inboxNames() == ["a.png"])

        #expect(try await waitUntil { try box.libraryContents().count == 1 })
        #expect(arrivals.withValue { $0 } == ["a.png"])
    }

    @Test func 到达回调抛错时报告failed且文件照常归档() async throws {
        let box = try Sandbox()
        let filer = ScreenshotFiler(config: box.config())
        let events = Locked<[FilingEvent]>([])
        let watching = Task {
            try await filer.watch(name: stub(["a.png": named("名字")]), onArrival: { _ in throw ClipboardDown() }, onEvent: { event in events.withValue { $0.append(event) } })
        }
        defer { watching.cancel() }
        try await Task.sleep(for: .milliseconds(200))  // 等启动那一遍做完：启动时已在的文件不算到达
        let data = try box.put("a.png")

        #expect(try await waitUntil { try box.libraryContents() == ["聊天记录/名字.png": data] })
        let failure = failures(events).only as? FilingFailure
        #expect(failure?.image.lastPathComponent == "a.png")
        #expect(failure?.underlying is ClipboardDown)
    }
}

@Suite("剪贴板")
struct PasteboardTests {
    /// 现场编码一张 2×2 的 PNG，返回其字节。
    private func pngBytes() throws -> Data {
        let context = CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func 放入文件原始字节_类型为文件自身类型_替换原有内容() throws {
        let box = try Sandbox()
        let image = box.inbox.appending(path: "a.png")
        let bytes = try pngBytes()
        try bytes.write(to: image)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("原有内容", forType: .string)

        try copyImageToPasteboard(image, pasteboard: pasteboard)

        #expect(pasteboard.data(forType: .png) == bytes)
        #expect(pasteboard.string(forType: .string) == nil)
    }

    @Test func 文件不存在时抛错() throws {
        let box = try Sandbox()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #expect(throws: (any Error).self) { try copyImageToPasteboard(box.inbox.appending(path: "不存在.png"), pasteboard: pasteboard) }
    }
}

private extension Array {
    /// 恰好一个元素时返回它，否则 nil。
    var only: Element? { count == 1 ? first : nil }
}
