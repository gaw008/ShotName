import AppKit
import ScreenshotNaming
import SwiftUI

/// 菜单栏程序只用到配置文件的 filing 和 menu 两段，其余段落忽略。
struct MenuConfigFile: Decodable {
    let filing: FilingConfig
    let menu: MenuConfig
}

struct MenuConfig: Decodable {
    /// 面板里列出的截图张数。
    let recentCount: Int
    /// 缩略图的最大边长（点）。
    let thumbnailSize: Double
    /// 面板宽度（点）。
    let panelWidth: Double
    /// 面板开着时重新读取文件夹的间隔（秒）。面板关着时不读。
    let refreshSeconds: Double
}

/// 读取 `--config <路径>`；用法不对或配置读不了时写标准错误并退出，与 shotname 的退出码约定一致（用法 2，其余 1）。
private func loadConfigFile() -> MenuConfigFile {
    let arguments = CommandLine.arguments.dropFirst()
    guard arguments.count == 2, arguments.first == "--config" else {
        FileHandle.standardError.write(Data("用法：\n  shotname-menu --config <config.json>\n".utf8))
        exit(2)
    }
    do {
        return try JSONDecoder().decode(MenuConfigFile.self, from: Data(contentsOf: URL(filePath: arguments.last!)))
    } catch {
        FileHandle.standardError.write(Data("错误：\(error)\n".utf8))
        exit(1)
    }
}

@main
struct ShotnameMenuApp: App {
    private let config: MenuConfig
    @State private var model: RecentScreenshotsModel

    init() {
        let configFile = loadConfigFile()
        config = configFile.menu
        _model = State(initialValue: RecentScreenshotsModel(filer: ScreenshotFiler(config: configFile.filing), config: configFile.menu))
        // 纯可执行文件没有 Info.plist，用 .accessory 代替 LSUIElement：不出现在 Dock 和 Cmd-Tab 里。
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    var body: some Scene {
        MenuBarExtra("最近截图", systemImage: "photo.on.rectangle") {
            RecentScreenshotsPanel(model: model, config: config)
        }
        .menuBarExtraStyle(.window)
    }
}
