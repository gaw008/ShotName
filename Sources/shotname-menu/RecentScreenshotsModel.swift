import AppKit
import ScreenshotNaming

/// 面板里的一行：一张截图和它的缩略图（生成失败时是失败原因）。
struct ScreenshotItem: Identifiable, Sendable {
    let screenshot: RecentScreenshot
    let thumbnail: Result<CGImage, any Error>
    var id: URL { screenshot.url }
}

/// 面板显示的数据。每次都从文件夹现读，不另存清单；只在内存里按"路径 + 修改时间"缓存缩略图，
/// 因为面板开着时每秒都要重读，而缩略图要解码整张原图，同一个文件没变就没必要再解一次。
@MainActor @Observable
final class RecentScreenshotsModel {
    /// 最近一次读取的结果；读取失败时是失败原因，原样显示在面板里。
    private(set) var items: Result<[ScreenshotItem], any Error>

    private let filer: ScreenshotFiler
    private let config: MenuConfig

    init(filer: ScreenshotFiler, config: MenuConfig) {
        self.filer = filer
        self.config = config
        items = Self.load(filer: filer, config: config, thumbnailScale: Self.thumbnailScale(), cached: [:])
    }

    /// 面板可见期间运行：立即读一次，之后每 refreshSeconds 秒读一次，直到所在任务被取消（面板关闭时 SwiftUI 会取消它）。
    /// 文件被 watch 改名移走后，下一次读取就会换成新路径，所以列表里不会长时间留着已失效的路径。
    func keepRefreshed() async {
        while true {
            let (filer, config, scale) = (filer, config, Self.thumbnailScale())
            // 缓存只保留上一次列表里的项，不会无限增长。
            let cached: [RecentScreenshot: Result<CGImage, any Error>] = switch items {
            case .success(let list): Dictionary(uniqueKeysWithValues: list.map { ($0.screenshot, $0.thumbnail) })
            case .failure: [:]
            }
            // 读目录、生成缩略图都放到主线程以外，不卡住界面。
            items = await Task.detached { Self.load(filer: filer, config: config, thumbnailScale: scale, cached: cached) }.value
            do {
                try await Task.sleep(for: .seconds(config.refreshSeconds))
            } catch {
                return  // 面板关闭
            }
        }
    }

    /// 缩略图按所有屏幕里最高的像素密度生成，拖到哪块屏幕上都清晰。
    private static func thumbnailScale() -> Double {
        Double(NSScreen.screens.map(\.backingScaleFactor).max()!)
    }

    nonisolated private static func load(
        filer: ScreenshotFiler, config: MenuConfig, thumbnailScale: Double, cached: [RecentScreenshot: Result<CGImage, any Error>]
    ) -> Result<[ScreenshotItem], any Error> {
        let pixels = Int((config.thumbnailSize * thumbnailScale).rounded())
        return Result {
            try filer.recentScreenshots(limit: config.recentCount).map { screenshot in
                ScreenshotItem(
                    screenshot: screenshot,
                    thumbnail: cached[screenshot] ?? Result { try thumbnail(of: screenshot.url, maxWidth: pixels, maxHeight: pixels) }
                )
            }
        }
    }
}
