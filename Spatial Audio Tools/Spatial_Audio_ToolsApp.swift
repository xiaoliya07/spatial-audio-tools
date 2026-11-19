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
        NotificationCenter.default.post(name: .playbackOpenFiles, object: nil, userInfo: ["urls": urls])
    }
}

@main
struct Spatial_Audio_ToolsApp: App {
    @NSApplicationDelegateAdaptor(DecoderAppDelegate.self) private var appDelegate
    @StateObject private var model = ConversionModel()
    @StateObject private var windowState = WindowState()
    var body: some Scene {
        WindowGroup {
            ContentView(model: model, windowState: windowState, registerShutdown: appDelegate.registerShutdown)
                .environmentObject(model)
                .environmentObject(windowState)
        }
        .defaultSize(width: MainWindowLayout.size.width, height: MainWindowLayout.size.height)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
    }
}
