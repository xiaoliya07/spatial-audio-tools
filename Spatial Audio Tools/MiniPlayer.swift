import AppKit
import SwiftUI

struct MiniPlayer: View {
    @ObservedObject var model: AudioWorkspaceModel
    @Binding var queueVisible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 11) {
            TransportButton(title: "后退 10 秒", symbol: "gobackward.10", disabled: model.currentFile == nil) { model.seek(by: -10) }
            TransportButton(title: model.isPlaying ? "暂停" : "播放", symbol: model.isPlaying ? "pause.fill" : "play.fill", prominent: true, disabled: model.currentFile == nil) { model.togglePlayback() }
            TransportButton(title: "前进 10 秒", symbol: "goforward.10", disabled: model.currentFile == nil) { model.seek(by: 10) }
            Image(systemName: "waveform").frame(width: 34, height: 34).background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(model.currentFile?.deletingPathExtension().lastPathComponent ?? "尚未选择音频").font(.caption.weight(.semibold)).lineLimit(1)
                Text(model.playerStatus).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: 180, alignment: .leading)
            Text(model.timeString(model.elapsed)).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
            Slider(value: $model.elapsed, in: 0...max(1, model.duration), onEditingChanged: model.setScrubbing)
                .disabled(model.duration <= 0).accessibilityLabel("播放进度")
            Text(model.timeString(model.duration)).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
            Button { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { queueVisible.toggle() } } label: { Image(systemName: "sidebar.right").frame(width: 30, height: 30) }
                .buttonStyle(.plain).foregroundStyle(queueVisible ? Color.accentColor : Color.secondary).help("显示或隐藏播放列表").accessibilityLabel("显示或隐藏播放列表")
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
    }
}

struct TransportButton: View {
    let title: String
    let symbol: String
    var prominent = false
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: prominent ? 14 : 12, weight: .semibold))
                .frame(width: prominent ? 34 : 30, height: prominent ? 34 : 30)
                .background(prominent ? Color.accentColor : Color.primary.opacity(0.07), in: Circle())
                .foregroundStyle(prominent ? Color.white : Color.primary)
        }
        .buttonStyle(.plain).disabled(disabled).opacity(disabled ? 0.4 : 1)
        .help(title).accessibilityLabel(title)
    }
}
