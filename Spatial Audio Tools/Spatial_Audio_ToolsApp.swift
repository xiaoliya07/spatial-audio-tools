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

@main
struct Spatial_Audio_ToolsApp: App {
    @NSApplicationDelegateAdaptor(DecoderAppDelegate.self) private var appDelegate
    @StateObject private var model = ConversionModel()
    @StateObject private var windowState = WindowState()
    var body: some Scene {
        // 单窗口：Window 而不是 WindowGroup。
        // WindowGroup 在 application(_:open:) 被调用时会自动再开一个窗口，
        // 于是两个窗口各持一个 PlaybackModel，表现为「两个窗口一起播放」，
        // 且多出来的那个窗口关不掉。播放器天生只应有一个输出。
        Window("空间音频工具", id: "main") {
            ContentView(model: model, windowState: windowState, registerShutdown: appDelegate.registerShutdown)
                .environmentObject(model)
                .environmentObject(windowState)
        }
        .defaultSize(width: MainWindowLayout.size.width, height: MainWindowLayout.size.height)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            WorkspacePanelCommands()
            CommandGroup(replacing: .appSettings) {
                Button("设置…") {
                    NotificationCenter.default.post(name: .openWorkspacePreferences, object: nil)
                }.keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

extension Notification.Name {
    static let openWorkspacePreferences = Notification.Name("SpatialAudioTools.openWorkspacePreferences")
}

private struct WorkspacePanelCommands: Commands {
    @FocusedObject private var navigation: WorkspaceNavigation?
    @AppStorage("workspace.sidebarCollapsed") private var collapsed = false

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Button(collapsed ? "显示边栏" : "隐藏边栏") { collapsed.toggle() }
                .keyboardShortcut("s", modifiers: [.control, .command])
                .disabled(navigation == nil)
            Button(navigation?.inspectorPresented == true ? "隐藏检查器" : "显示检查器") {
                guard let navigation else { return }
                navigation.inspector = navigation.inspectorPresented ? nil : navigation.lastInspector
            }
            .keyboardShortcut("i", modifiers: [.option, .command])
            .disabled(navigation == nil)
        }
    }
}
