//
//  ContentView.swift
//  Spatial Audio Tools
//
//  Created by 栗崇轩 on 2026/10/9.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var model: AudioWorkspaceModel
    @State private var page: WorkspacePage = .playback
    @State private var queueVisible = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 190, ideal: 205, max: 235)
        } detail: {
            VStack(spacing: 0) {
                switch page {
                case .playback:
                    PlaybackWorkspace(model: model, queueVisible: $queueVisible)
                    MiniPlayer(model: model, queueVisible: $queueVisible)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 16)
                case .render:
                    RenderWorkspace(model: model)
                case .rebuild:
                    ToolWorkspace(page: .rebuild, model: model)
                case .renderADM:
                    ToolWorkspace(page: .renderADM, model: model)
                }
            }
            .frame(minWidth: 840, minHeight: 580)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .fileImporter(isPresented: $model.isImporting, allowedContentTypes: [.audio, .movie], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.addFiles(urls) }
        }
        .task { model.startMetering() }
        .dropDestination(for: URL.self) { urls, _ in
            model.addFiles(urls)
            return !urls.isEmpty
        }
        .focusedSceneObject(model)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "waveform.path")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 34, height: 34)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Spatial Audio").font(.system(size: 14, weight: .semibold))
                    Text("E-AC-3  /  JOC").font(.system(size: 9, weight: .bold, design: .rounded)).tracking(0.8).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 14)

            ForEach(WorkspacePage.allCases) { destination in
                SidebarItem(page: destination, selected: page == destination) {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { page = destination }
                }
            }

            Spacer()
            VStack(alignment: .leading, spacing: 4) {
                Text("SPATIAL AUDIO TOOLS").font(.system(size: 9, weight: .bold, design: .rounded)).tracking(0.7)
                Text("macOS · v1.0").font(.caption2)
            }
            .foregroundStyle(.tertiary)
            .padding(8)
        }
        .padding(10)
    }
}

#Preview { ContentView(model: AudioWorkspaceModel()) }
