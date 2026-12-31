//
//  Spatial_Audio_ToolsApp.swift
//  Spatial Audio Tools
//
//  Created by 栗崇轩 on 2026/10/9.
//

import SwiftUI
import AppKit

private enum MainWindowLayout {
    // The reference window is 2652 × 1902 pixels on a 2× Retina display.
    static let size = NSSize(width: 1326, height: 951)
}

@MainActor
/// 待处理的外部打开文件。主线程独占，用锁保护避免视图与代理竞争。
final class PendingOpenFiles: @unchecked Sendable {
    static let shared = PendingOpenFiles()
    private let lock = NSLock()
    private var urls: [URL] = []

    func enqueue(_ new: [URL]) {
        lock.withLock { urls.append(contentsOf: new) }
    }

    /// 取出并清空，避免重复加载同一个文件。
    func drain() -> [URL] {
        lock.withLock {
            let all = urls
            urls.removeAll()
            return all
        }
    }
}

extension Notification.Name {
    /// 外部通过访达 / open 命令传来的音频文件。
    static let playbackOpenFiles = Notification.Name("SpatialAudioTools.playbackOpenFiles")
}

final class DecoderAppDelegate: NSObject, NSApplicationDelegate {
    private var shutdownHandlers: [UUID: () -> Void] = [:]

    func registerShutdown(_ id: UUID, handler: @escaping () -> Void) {
        shutdownHandlers[id] = handler
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Keep cleanup alive after SwiftUI has torn down the closed window.
        // A view's willTerminate subscription can disappear before this point.
        for shutdown in shutdownHandlers.values { shutdown() }
        shutdownHandlers.removeAll()
        PlaybackEngineWarmup.cancel()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        PlaybackEngineWarmup.start()
        // Use the compiled Icon Composer fallback when Launch Services supplies
        // a cached generic icon (for example after launching an Xcode build).
        if let url = Bundle.main.url(forResource: "eac3decoder", withExtension: "icns"),
           let image = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = image
        }
        // Apply the requested launch frame every time, including after macOS
        // restores a previously resized window. Resizing remains available afterward.
        DispatchQueue.main.async {
            guard let window = NSApp.windows.first(where: { $0.canBecomeMain }) else { return }
            let screen = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? window.frame
            let size = NSSize(width: min(MainWindowLayout.size.width, screen.width),
                              height: min(MainWindowLayout.size.height, screen.height))
            let origin = NSPoint(x: screen.midX - size.width / 2,
                                 y: screen.midY - size.height / 2)
            window.setFrame(NSRect(origin: origin, size: size), display: true)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// 支持「用本应用打开」与拖到 Dock 图标：访达、命令行 open 都会走这里。
    /// 之前没有实现，所以 open -a 传进来的文件会被丢弃。
    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        // 单窗口场景下不会自动新建窗口，需要把已有主窗口带到前台，
        // 否则用户点了文件却看不到界面变化。
        application.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        }
        // 先入队再发通知：通知可能在 ContentView 订阅前就发出而丢失，
        // 队列保证文件不会丢，ContentView 出现时会回捞。
        PendingOpenFiles.shared.enqueue(urls)
        NotificationCenter.default.post(name: .playbackOpenFiles, object: nil, userInfo: ["urls": urls])
    }
}

enum WorkspaceLanguage {
    static func useForSystemControls(_ language: String) {
        // AppKit reads the app language when the process starts.
        let languages = [language]
        if UserDefaults.standard.stringArray(forKey: "AppleLanguages") != languages {
            UserDefaults.standard.set(languages, forKey: "AppleLanguages")
        }
    }

    static func text(_ key: String, locale: Locale) -> String {
        guard locale.identifier == "en",
              let path = Bundle.main.path(forResource: "en", ofType: "lproj"),
              let bundle = Bundle(path: path) else { return key }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }
}

@main
struct Spatial_Audio_ToolsApp: App {
    @NSApplicationDelegateAdaptor(DecoderAppDelegate.self) private var appDelegate
    @StateObject private var model = ConversionModel()
    @StateObject private var windowState = WindowState()
    @AppStorage("workspace.language") private var language = "zh-Hans"

    var body: some Scene {
        // 单窗口：Window 而不是 WindowGroup。
        // WindowGroup 在 application(_:open:) 被调用时会自动再开一个窗口，
        // 于是两个窗口各持一个 PlaybackModel，表现为「两个窗口一起播放」，
        // 且多出来的那个窗口关不掉。播放器天生只应有一个输出。
        Window(WorkspaceLanguage.text("空间音频工具", locale: Locale(identifier: language)), id: "main") {
            ContentView(model: model, windowState: windowState, registerShutdown: appDelegate.registerShutdown)
                .environmentObject(model)
                .environmentObject(windowState)
                .environment(\.locale, Locale(identifier: language))
                .onChange(of: language, initial: true) { _, language in
                    WorkspaceLanguage.useForSystemControls(language)
                }
        }
        .defaultSize(width: MainWindowLayout.size.width, height: MainWindowLayout.size.height)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            WorkspacePanelCommands(locale: Locale(identifier: language))
            WorkspacePageCommands(locale: Locale(identifier: language))
            WorkspacePlaybackCommands(locale: Locale(identifier: language))
            WorkspaceWindowLayoutCommands(locale: Locale(identifier: language))
            CommandGroup(replacing: .appSettings) {
                Button(WorkspaceLanguage.text("设置…", locale: Locale(identifier: language))) {
                    NotificationCenter.default.post(name: .openWorkspacePreferences, object: nil)
                }.keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

extension Notification.Name {
    static let openWorkspacePreferences = Notification.Name("SpatialAudioTools.openWorkspacePreferences")
}

extension FocusedValues {
    @Entry var workspacePage: Binding<WorkspacePage>?
    @Entry var workspaceSidebar: Binding<Bool>?
    @Entry var workspaceInspector: Binding<Bool>?
    @Entry var workspacePlaylist: Binding<Bool>?
    @Entry var workspaceLyrics: Binding<Bool>?
}

private struct WorkspacePageCommands: Commands {
    let locale: Locale
    @FocusedValue(\.workspacePage) private var selection
    @AppStorage(ADMEncodingPagePreference.storageKey) private var showsADMEncoding = false

    var body: some Commands {
        CommandMenu(WorkspaceLanguage.text("页面", locale: locale)) {
            ForEach(WorkspacePage.mainPages) { page in pageItem(page) }
            Divider()
            ForEach(WorkspacePage.audioToolPages(showsADMEncoding: showsADMEncoding)) { page in pageItem(page) }
            Divider()
            ForEach(WorkspacePage.otherPages) { page in pageItem(page) }
        }
    }

    private func pageItem(_ page: WorkspacePage) -> some View {
        Toggle(WorkspaceLanguage.text(page.title, locale: locale), isOn: Binding(
            get: { selection?.wrappedValue == page },
            set: { _ in selection?.wrappedValue = page }
        ))
        .keyboardShortcut(page.menuShortcut)
        .disabled(selection == nil)
    }
}

private extension WorkspacePage {
    var menuShortcut: KeyboardShortcut? {
        switch self {
        case .home: KeyboardShortcut("1")
        case .appleMusicDownload: KeyboardShortcut("2")
        case .spatialPlayback: KeyboardShortcut("3")
        case .atmosRendering: KeyboardShortcut("4")
        case .admOptimization: KeyboardShortcut("5")
        case .monitorVideoExport: KeyboardShortcut("6")
        case .speakerLayout: KeyboardShortcut("7")
        case .settings: KeyboardShortcut("8")
        case .admRendering: KeyboardShortcut("9")
        case .decode360RA, .decodeAudioVivid: nil
        }
    }
}

private struct WorkspacePanelCommands: Commands {
    let locale: Locale
    @FocusedValue(\.workspaceSidebar) private var sidebar
    @FocusedValue(\.workspaceInspector) private var inspector
    @FocusedValue(\.workspacePlaylist) private var playlist
    @FocusedValue(\.workspaceLyrics) private var lyrics

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Button(WorkspaceLanguage.text(sidebar?.wrappedValue == true ? "隐藏边栏" : "显示边栏", locale: locale)) {
                sidebar?.wrappedValue.toggle()
            }
            .keyboardShortcut("s", modifiers: [.control, .command])
            .disabled(sidebar == nil)
            Button(WorkspaceLanguage.text(playlist?.wrappedValue == true ? "隐藏播放列表" : "显示播放列表", locale: locale)) {
                playlist?.wrappedValue.toggle()
            }
            .keyboardShortcut("l", modifiers: [.option, .command])
            .disabled(playlist == nil)
            Button(WorkspaceLanguage.text(lyrics?.wrappedValue == true ? "隐藏歌词" : "显示歌词", locale: locale)) {
                lyrics?.wrappedValue.toggle()
            }
            .disabled(lyrics == nil)
            Divider()
            Button(WorkspaceLanguage.text(inspector?.wrappedValue == true ? "隐藏检查器" : "显示检查器", locale: locale)) {
                inspector?.wrappedValue.toggle()
            }
            .keyboardShortcut("i", modifiers: [.option, .command])
            .disabled(inspector == nil)
        }
    }
}


private struct WorkspaceWindowLayoutCommands: Commands {
    let locale: Locale
    @FocusedObject private var windowState: WindowState?

    var body: some Commands {
        CommandMenu(WorkspaceLanguage.text("窗口比例", locale: locale)) {
            ForEach(WindowState.LayoutPreset.allCases) { preset in
                Toggle(WorkspaceLanguage.text(preset.title, locale: locale), isOn: Binding(
                    get: { windowState?.selectedLayoutPreset == preset },
                    set: { selected in if selected { windowState?.apply(preset) } }
                ))
            }
            Divider()
            Button(WorkspaceLanguage.text("恢复默认", locale: locale)) { windowState?.restoreDefault() }
        }
    }
}

private struct WorkspacePlaybackCommands: Commands {
    let locale: Locale
    @FocusedObject private var player: PlaybackModel?

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button(WorkspaceLanguage.text("添加音频…", locale: locale)) { player?.chooseFile() }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(player == nil)
        }
        CommandMenu(WorkspaceLanguage.text("播放", locale: locale)) {
            Button(WorkspaceLanguage.text(player?.playing == true && player?.paused == false ? "暂停" : "播放", locale: locale)) {
                guard let player else { return }
                if player.playing { player.pause() } else { player.play() }
            }
            .disabled(player?.file == nil)
            Divider()
            Button(WorkspaceLanguage.text("上一首", locale: locale)) { player?.previousTrack() }
                .disabled(player?.file == nil)
            Button(WorkspaceLanguage.text("下一首", locale: locale)) { player?.nextTrack() }
                .disabled(player?.canPlayNext != true)
        }
    }
}
