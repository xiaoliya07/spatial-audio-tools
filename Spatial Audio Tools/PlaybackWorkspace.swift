import AppKit
import SwiftUI

struct PlaybackWorkspace: View {
    @ObservedObject var model: AudioWorkspaceModel
    @Binding var queueVisible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("播放 Atmos").font(.system(size: 26, weight: .bold, design: .rounded))
                    Text(model.currentFile?.deletingPathExtension().lastPathComponent ?? "E-AC-3 JOC · 多声道音频")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button { model.isImporting = true } label: { Label("导入音频", systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)

            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 11) {
                    HStack(spacing: 9) {
                        Picker("播放引擎", selection: $model.engine) {
                            ForEach(PlaybackEngine.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 162)
                        .disabled(model.decoding)
                        Picker("扬声器布局", selection: $model.layout) {
                            ForEach(AudioLayout.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 172)
                        Spacer(minLength: 4)
                        Menu {
                            Button("清除过载", action: model.clearAlarms)
                            Button("清除峰值", action: model.clearPeaks)
                        } label: { Image(systemName: "arrow.counterclockwise") }
                        .menuStyle(.borderlessButton).frame(width: 30).help("重置监视器")
                    }
                    MeterPanel(model: model)
                }
                .frame(maxWidth: .infinity)

                if queueVisible {
                    QueuePanel(model: model)
                        .frame(width: 258)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 20)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: queueVisible)
            Spacer(minLength: 0)
        }
    }
}
