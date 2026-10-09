//
//  Spatial_Audio_ToolsApp.swift
//  Spatial Audio Tools
//
//  Created by 栗崇轩 on 2026/10/9.
//

import SwiftUI
import AppKit

final class DecoderAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        PlaybackEngineWarmup.start()
        // Use the compiled Icon Composer fallback when Launch Services supplies
        // a cached generic icon (for example after launching an Xcode build).
        if let url = Bundle.main.url(forResource: "eac3decoder", withExtension: "icns"),
           let image = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = image
        }
        // Migrate the oversized frame restored by earlier split-column constraints
        // once, then continue respecting the user's own window size thereafter.
        DispatchQueue.main.async {
            let key = "windowLayoutV141"
            guard !UserDefaults.standard.bool(forKey: key),
                  let window = NSApp.windows.first(where: { $0.canBecomeMain }) else { return }
            let screen = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
            let size = NSSize(width: min(1392, screen?.width ?? 1392),
                              height: min(820, screen?.height ?? 820))
            window.setContentSize(size)
            window.center()
            UserDefaults.standard.set(true, forKey: key)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct Spatial_Audio_ToolsApp: App {
    @NSApplicationDelegateAdaptor(DecoderAppDelegate.self) private var appDelegate
    @StateObject private var model = ConversionModel()
    @StateObject private var windowState = WindowState()
    var body: some Scene {
        WindowGroup {
            ContentView(model: model, windowState: windowState)
                .environmentObject(model)
                .environmentObject(windowState)
        }
        .defaultSize(width: 1392, height: 820)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
    }
}
