import Combine
import SwiftUI

private struct LyricsRowHeightPreferenceKey: PreferenceKey {
    static let defaultValue: [Int: CGFloat] = [:]

    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

@MainActor
private final class LyricsPlaybackState: ObservableObject {
    @Published private(set) var activeCue: Int?
    @Published private(set) var scrollCue: Int?
    private var subscription: AnyCancellable?

    init(clock: PlaybackClockState, document: PlaybackLyricsDocument, preDelay: TimeInterval) {
        activeCue = document.activeCueIndex(at: clock.elapsed)
        scrollCue = document.scrollCueIndex(at: clock.elapsed, preDelay: preDelay)
        subscription = clock.$elapsed
            .map { elapsed in
                CueState(active: document.activeCueIndex(at: elapsed),
                         scroll: document.scrollCueIndex(at: elapsed, preDelay: preDelay))
            }
            .removeDuplicates()
            .sink { [weak self] state in
                self?.activeCue = state.active
                self?.scrollCue = state.scroll
            }
    }

    private struct CueState: Equatable {
        let active: Int?
        let scroll: Int?
    }
}

struct PlaybackTimedLyricsView: View {
    let document: PlaybackLyricsDocument
    let clock: PlaybackClockState
    let canSeek: Bool
    let seek: (Double) -> Void
    private let preDelay: TimeInterval = 0.55
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @StateObject private var playback: LyricsPlaybackState
    @State private var cueHeights: [Int: CGFloat] = [:]

    init(document: PlaybackLyricsDocument, clock: PlaybackClockState, canSeek: Bool, seek: @escaping (Double) -> Void) {
        self.document = document
        self.clock = clock
        self.canSeek = canSeek
        self.seek = seek
        self._playback = StateObject(wrappedValue: LyricsPlaybackState(clock: clock, document: document,
                                                                        preDelay: 0.55))
    }

    var body: some View {
        GeometryReader { geometry in
            if document.cues.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 30) {
                        ForEach(Array(document.plainLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .foregroundStyle(.primary.opacity(0.75))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .font(.system(size: min(34, max(26, geometry.size.width * 0.1)), weight: .bold))
                    .padding(.horizontal, 24)
                    .padding(.top, geometry.size.height * 0.06)
                }
                .scrollIndicators(.hidden)
            } else {
                let fontSize = min(34, max(26, geometry.size.width * 0.1))
                let anchor = playback.scrollCue ?? 0

                ZStack(alignment: .topLeading) {
                    ForEach(document.cues) { cue in
                        Button {
                            seek(max(0, cue.time))
                        } label: {
                            Text(cue.text.isEmpty ? "•••" : cue.text)
                                .font(.system(size: fontSize, weight: .bold))
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                                .foregroundStyle(.primary.opacity(opacity(for: cue.id)))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .animation(reduceMotion ? nil : .easeInOut(duration: 0.24),
                                           value: playback.activeCue)
                        }
                        .buttonStyle(.plain)
                        .disabled(!canSeek)
                        .accessibilityValue(playback.activeCue == cue.id ? "当前歌词" : "")
                        .accessibilityHint("从这句歌词开始播放")
                        .frame(width: max(0, geometry.size.width - 48), alignment: .leading)
                        .padding(.horizontal, 24)
                        .background {
                            GeometryReader { rowGeometry in
                                Color.clear.preference(key: LyricsRowHeightPreferenceKey.self,
                                                       value: [cue.id: rowGeometry.size.height])
                            }
                        }
                        .offset(y: geometry.size.height * 0.08 + verticalOffset(for: cue.id, anchor: anchor,
                                                                                 fontSize: fontSize))
                        .animation(rowAnimation(for: cue.id, anchor: anchor), value: anchor)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
                .onPreferenceChange(LyricsRowHeightPreferenceKey.self) { cueHeights = $0 }
                .mask {
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0), .init(color: .black, location: 0.06),
                        .init(color: .black, location: 0.87), .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
            }
        }
    }

    private func rowAnimation(for index: Int, anchor: Int) -> Animation? {
        guard !reduceMotion else { return nil }
        let handoffDelay = 0.07
        let rowDelay: Double
        if index < anchor {
            rowDelay = 0
        } else if index == anchor {
            rowDelay = handoffDelay
        } else {
            rowDelay = min(handoffDelay + Double(index - anchor - 1) * 0.055, 0.30)
        }
        let duration = index == anchor ? 0.34 : max(0.32, preDelay - rowDelay * 0.35)
        return .easeInOut(duration: duration).delay(rowDelay)
    }

    private func verticalOffset(for index: Int, anchor: Int, fontSize: CGFloat) -> CGFloat {
        guard index != anchor else { return 0 }
        if index > anchor {
            return document.cues[anchor..<index].reduce(CGFloat.zero) { total, cue in
                total + rowHeight(for: cue.id, fontSize: fontSize) + 30
            }
        }
        return -document.cues[index..<anchor].reduce(CGFloat.zero) { total, cue in
            total + rowHeight(for: cue.id, fontSize: fontSize) + 30
        }
    }

    private func rowHeight(for index: Int, fontSize: CGFloat) -> CGFloat {
        if let height = cueHeights[index] { return height }
        let lines = max(1, (document.cues[index].text.components(separatedBy: "\n").count))
        return max(fontSize * 1.3, fontSize * CGFloat(lines) * 1.2)
    }

    private func opacity(for index: Int) -> Double {
        if index == playback.activeCue, playback.scrollCue == playback.activeCue { return 1 }
        if contrast == .increased { return 0.65 }
        return max(0.2, 0.46 - Double(abs(index - (playback.activeCue ?? 0))) * 0.06)
    }
}
