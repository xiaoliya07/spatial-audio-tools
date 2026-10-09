import AppKit
import SwiftUI

struct QueuePanel: View {
    @ObservedObject var model: AudioWorkspaceModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("播放列表").font(.headline)
                    Text("\(model.tracks.count) 首曲目").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.removeAll() } label: { Image(systemName: "trash") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("清除播放列表").disabled(model.tracks.isEmpty)
            }
            .padding(14)
            Divider()

            if model.tracks.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "music.note.list").font(.title2).foregroundStyle(.tertiary)
                    Text("列表还是空的").font(.callout.weight(.medium))
                    Button("添加音频") { model.isImporting = true }.buttonStyle(.bordered).controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(Array(model.tracks.enumerated()), id: \.element.id) { index, track in
                            Button { model.select(track) } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: model.currentFile == track.url ? "waveform" : "music.note")
                                        .foregroundStyle(model.currentFile == track.url ? Color.accentColor : Color.secondary)
                                        .frame(width: 36, height: 36)
                                        .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(track.url.deletingPathExtension().lastPathComponent).lineLimit(1)
                                        Text(model.currentFile == track.url ? model.playerStatus : String(format: "%02d · %@", index + 1, track.url.pathExtension.uppercased()))
                                            .font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(8)
                                .background(model.currentFile == track.url ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(7)
                }
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
    }
}
