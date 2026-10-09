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
        // Use the compiled Icon Composer fallback when Launch Services supplies
        // a cached generic icon (for example after launching an Xcode build).
        if let url = Bundle.main.url(forResource: "eac3decoder", withExtension: "icns"),
           let image = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = image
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
        .defaultSize(width: 1120, height: 820)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
    }
}
