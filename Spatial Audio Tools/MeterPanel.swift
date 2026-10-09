import AppKit
import SwiftUI

struct MeterPanel: View {
    @ObservedObject var model: AudioWorkspaceModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("声道监视").font(.headline)
                    Text(model.meterDescription).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Label(model.isPlaying ? "正在播放" : "待机", systemImage: model.isPlaying ? "waveform" : "pause.circle")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(model.isPlaying ? .green : .secondary)
            }

            ScrollView(.horizontal, showsIndicators: true) {
            HStack(alignment: .bottom, spacing: 5) {
                VStack(spacing: 6) {
                    Text("dBFS").font(.system(size: 10, weight: .semibold)).frame(height: 8)
                    GeometryReader { geometry in
                        ForEach([0, -10, -20, -30, -40, -50, -60], id: \.self) { db in
                            Text("\(db)").font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                                .position(x: 16, y: CGFloat(-db) / 60 * geometry.size.height)
                        }
                    }.frame(width: 32, height: 250)
                    Spacer().frame(height: 68)
                }
                ForEach(Array(model.channelNames.enumerated()), id: \.offset) { index, channel in
                    MeterColumn(
                        name: channel,
                        level: model.meterLevels.indices.contains(index) ? model.meterLevels[index] : -60,
                        peak: model.peakLevels.indices.contains(index) ? model.peakLevels[index] : -60,
                        isMuted: model.muted.contains(index),
                        isSolo: model.solo.contains(index),
                        onSolo: { model.toggleSolo(index) },
                        onMute: { model.toggleMute(index) },
                        controlsEnabled: model.duration > 0 && index < 2
                    )
                    if index == model.channelNames.count - 1 {
                        Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1, height: 280).padding(.horizontal, 5)
                        MeterColumn(name: "左", level: model.outputLevels[0], peak: model.outputPeaks[0], isMuted: false, isSolo: false, onSolo: {}, onMute: {})
                        MeterColumn(name: "右", level: model.outputLevels[1], peak: model.outputPeaks[1], isMuted: false, isSolo: false, onSolo: {}, onMute: {})
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 8)
            }
        }
        .padding(15)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
    }
}

struct MeterColumn: View {
    let name: String
    let level: Double
    let peak: Double
    let isMuted: Bool
    let isSolo: Bool
    let onSolo: () -> Void
    let onMute: () -> Void
    var controlsEnabled = false

    private var meterHeight: CGFloat { CGFloat(min(1, max(0, (level + 60) / 60))) * 250 }
    private var peakOffset: CGFloat { CGFloat(min(1, max(0, (peak + 60) / 60))) * 248 }

    var body: some View {
        VStack(spacing: 6) {
            Capsule().fill(peak >= -1 ? Color.red : Color.red.opacity(0.18)).frame(width: 16, height: 8)
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    Color.red.opacity(0.25).frame(height: 20)
                    Color.yellow.opacity(0.3).frame(height: 62)
                    Color.green.opacity(0.26)
                }
                VStack(spacing: 0) {
                    Color.red.frame(height: 20)
                    Color.yellow.frame(height: 62)
                    Color.green
                }
                .frame(height: 250)
                .mask(alignment: .bottom) { Rectangle().frame(height: meterHeight) }
                Rectangle().fill(Color.primary.opacity(0.75)).frame(height: 2).offset(y: -peakOffset)
            }
            .frame(width: 16, height: 250)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .opacity(isMuted ? 0.28 : 1)
            Text(name).font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
            VStack(spacing: 3) {
                Button("S", action: onSolo).buttonStyle(MeterToggleStyle(active: isSolo, color: .yellow)).help("独奏 \(name)").accessibilityLabel("独奏 \(name)")
                Button("M", action: onMute).buttonStyle(MeterToggleStyle(active: isMuted, color: .red)).help("静音 \(name)").accessibilityLabel("静音 \(name)")
            }
            .disabled(!controlsEnabled)
        }
        .frame(width: 32)
    }
}

struct MeterToggleStyle: ButtonStyle {
    let active: Bool
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 9, weight: .bold))
            .frame(width: 28, height: 24)
            .background(active ? color : Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            .foregroundStyle(active ? Color.black : Color.secondary)
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}
