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

/// Keeps timed lyric scrolling sequential during normal playback. A clock
/// update can cross several cue timestamps at once; the view should still
/// present each line's upward movement instead of jumping to the last one.
@MainActor
private final class LyricsScrollCoordinator: ObservableObject {
    private(set) var displayedCue: Int?
    private var pendingCue: Int?
    private var task: Task<Void, Never>?
    private var scroll: ((Int, Bool) -> Void)?

    deinit { task?.cancel() }

    func connect(_ scroll: @escaping (Int, Bool) -> Void) {
        self.scroll = scroll
    }

    func update(target: Int?, immediate: Bool = false) {
        guard let target else {
            task?.cancel()
            task = nil
            pendingCue = nil
            displayedCue = nil
            return
        }
        if immediate || displayedCue == nil {
            task?.cancel()
            task = nil
            pendingCue = nil
            displayedCue = target
            scroll?(target, false)
            return
        }
        guard let displayedCue else { return }
        if target < displayedCue {
            // A backwards seek is a new reading position, so do not replay
            // every intervening line from the old position.
            task?.cancel()
            task = nil
            pendingCue = nil
            self.displayedCue = target
            scroll?(target, false)
            return
        }
        pendingCue = max(pendingCue ?? displayedCue, target)
        startIfNeeded()
    }

    func cancel() {
        task?.cancel()
        task = nil
        pendingCue = nil
        scroll = nil
    }

    private func startIfNeeded() {
        guard task == nil else { return }
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                guard let current = self.displayedCue,
                      let pending = self.pendingCue,
                      pending > current else { break }
                let next = current + 1
                self.displayedCue = next
                self.scroll?(next, true)
                // Match the pre-roll duration: each queued line gets its own
                // complete upward movement rather than being skipped.
                do { try await Task.sleep(for: .milliseconds(720)) }
                catch { return }
            }
            self.task = nil
        }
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
    @StateObject private var scrollCoordinator = LyricsScrollCoordinator()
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
                        .init(color: .clear, location: 0), .init(color: .black, location: 0.06),
                        .init(color: .black, location: 0.87), .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
                .onAppear {
                    scrollCoordinator.connect { cue, animated in
                        followCue(cue, using: proxy, animated: animated)
                    }
                    scrollCoordinator.update(target: playback.scrollCue, immediate: true)
                }
                .onChange(of: playback.scrollCue) { _, cue in
                    if !browsing { scrollCoordinator.update(target: cue) }
                }
                .onChange(of: browsing) { _, value in
                    if !value { scrollCoordinator.update(target: playback.scrollCue, immediate: true) }
                }
                .onDisappear { scrollCoordinator.cancel() }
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
            proxy.scrollTo(cue, anchor: UnitPoint(x: 0.5, y: 0.08))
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
