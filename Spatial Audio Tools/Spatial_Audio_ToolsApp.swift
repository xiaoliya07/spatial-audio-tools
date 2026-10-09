//
//  Spatial_Audio_ToolsApp.swift
//  Spatial Audio Tools
//
//  Created by 栗崇轩 on 2026/10/9.
//

import SwiftUI

@main
struct Spatial_Audio_ToolsApp: App {
    @StateObject private var model = AudioWorkspaceModel()
    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
        .defaultSize(width: 1380, height: 830)
        .windowToolbarStyle(.unifiedCompact)
        .commands { WorkspaceCommands() }
    }
}

struct WorkspaceCommands: Commands {
    @FocusedObject private var model: AudioWorkspaceModel?

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("导入音频…") { model?.isImporting = true }
                .keyboardShortcut("o", modifiers: .command)
        }
        CommandMenu("音频") {
            Button("播放 / 暂停") { model?.togglePlayback() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(model?.duration ?? 0 <= 0)
            Button("后退 10 秒") { model?.seek(by: -10) }
                .keyboardShortcut(.leftArrow, modifiers: .command)
            Button("前进 10 秒") { model?.seek(by: 10) }
                .keyboardShortcut(.rightArrow, modifiers: .command)
            Divider()
            Button("清除峰值") { model?.clearPeaks() }
            Button("清除过载") { model?.clearAlarms() }
        }
    }
}
