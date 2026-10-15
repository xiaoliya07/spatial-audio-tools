import Combine
import SwiftUI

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
    private let preDelay: TimeInterval = 0.72
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @StateObject private var playback: LyricsPlaybackState
    @State private var browsing = false
    @State private var lastInteraction = 0

    init(document: PlaybackLyricsDocument, clock: PlaybackClockState, canSeek: Bool, seek: @escaping (Double) -> Void) {
        self.document = document
        self.clock = clock
        self.canSeek = canSeek
        self.seek = seek
        self._playback = StateObject(wrappedValue: LyricsPlaybackState(clock: clock, document: document,
                                                                        preDelay: 0.72))
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    // Keep all lyric rows measured. Lazy rows can be inserted while
                    // ScrollViewReader is animating, which causes visible jumps.
                    VStack(alignment: .leading, spacing: 30) {
                        if document.cues.isEmpty {
                            ForEach(Array(document.plainLines.enumerated()), id: \.offset) { _, line in
                                Text(line).foregroundStyle(.primary.opacity(0.75))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        } else {
                            ForEach(document.cues) { cue in
                                Button {
                                    browsing = false
                                    seek(max(0, cue.time))
                                } label: {
                                    Text(cue.text.isEmpty ? "•••" : cue.text)
                                        .foregroundStyle(.primary.opacity(opacity(for: cue.id)))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(!canSeek)
                                .accessibilityValue(playback.activeCue == cue.id ? "当前歌词" : "")
                                .accessibilityHint("从这句歌词开始播放")
                                .id(cue.id)
                            }
                        }
                    }
                    .font(.system(size: min(34, max(26, geometry.size.width * 0.1)), weight: .bold))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24)
                    .padding(.top, geometry.size.height * (document.cues.isEmpty ? 0.06 : 0.10))
                    .padding(.bottom, geometry.size.height * 0.6)
                }
                .scrollIndicators(.hidden)
                .modifier(LyricsScrollInteraction {
                    browsing = true
                    lastInteraction += 1
                })
                .mask {
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0), .init(color: .black, location: 0.09),
                        .init(color: .black, location: 0.87), .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
                .onAppear { followCue(playback.scrollCue, using: proxy, animated: false) }
                .onChange(of: playback.scrollCue) { _, cue in
                    if !browsing { followCue(cue, using: proxy, animated: true) }
                }
                .onChange(of: browsing) { _, value in
                    if !value { followCue(playback.scrollCue, using: proxy, animated: true) }
                }
                .task(id: lastInteraction) {
                    guard lastInteraction > 0 else { return }
                    do { try await Task.sleep(for: .seconds(4)) } catch { return }
                    browsing = false
                }
            }
        }
    }

    private func followCue(_ cue: Int?, using proxy: ScrollViewProxy, animated: Bool) {
        guard let cue, !document.cues.isEmpty else { return }
        // The target is selected 720 ms early. A fixed, short move makes
        // each lower line travel upward once instead of repeatedly re-layouting.
        withAnimation(animated && !reduceMotion ? .easeInOut(duration: preDelay) : nil) {
            proxy.scrollTo(cue, anchor: UnitPoint(x: 0.5, y: 0.10))
        }
    }

    private func opacity(for index: Int) -> Double {
        guard let active = playback.activeCue else { return contrast == .increased ? 0.65 : 0.42 }
        if index == active { return 1 }
        if contrast == .increased { return 0.65 }
        return max(0.2, 0.48 - Double(abs(index - active)) * 0.055)
    }
}

private struct LyricsScrollInteraction: ViewModifier {
    let onScroll: () -> Void
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.onScrollPhaseChange { _, phase in
                if phase == .interacting || phase == .decelerating { onScroll() }
            }
        } else {
            content.simultaneousGesture(DragGesture(minimumDistance: 3).onChanged { _ in onScroll() })
        }
    }
}
