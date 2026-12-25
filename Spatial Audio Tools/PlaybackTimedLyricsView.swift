import Combine
import SwiftUI

@MainActor
private final class LyricsPlaybackState: ObservableObject {
    @Published private var cues: CueState
    var activeCue: Int? { cues.active }
    var scrollCue: Int? { cues.scroll }
    private var subscription: AnyCancellable?

    init(clock: PlaybackClockState, document: PlaybackLyricsDocument, preDelay: TimeInterval) {
        let time = PlaybackLyricsTiming.presentationTime(at: clock.elapsed)
        cues = CueState(active: document.activeCueIndex(at: time),
                        scroll: document.scrollCueIndex(at: time, preDelay: preDelay))
        subscription = clock.$elapsed
            .map { elapsed in
                let time = PlaybackLyricsTiming.presentationTime(at: elapsed)
                return CueState(active: document.activeCueIndex(at: time),
                                scroll: document.scrollCueIndex(at: time, preDelay: preDelay))
            }
            .removeDuplicates()
            .sink { [weak self] state in
                self?.cues = state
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
    let isPlaying: Bool
    let seek: (Double) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @StateObject private var playback: LyricsPlaybackState
    var isPresented = true
    var immersive = false

    init(document: PlaybackLyricsDocument, clock: PlaybackClockState, canSeek: Bool, isPlaying: Bool = false,
         isPresented: Bool = true, immersive: Bool = false, seek: @escaping (Double) -> Void) {
        self.document = document
        self.clock = clock
        self.canSeek = canSeek
        self.isPlaying = isPlaying
        self.isPresented = isPresented
        self.immersive = immersive
        self.seek = seek
        self._playback = StateObject(wrappedValue: LyricsPlaybackState(clock: clock, document: document,
                                                                        preDelay: PlaybackLyricsTiming.scrollPreDelay))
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
                    .font(Font(PlaybackLyricsTypography.font(for: geometry.size.width, scale: immersive ? 1.2 : 1)))
                    .padding(.horizontal, 24)
                    .padding(.top, geometry.size.height * 0.06)
                }
                .scrollIndicators(.hidden)
            } else {
                PlaybackLyricsSurface(document: document, activeCue: playback.activeCue,
                    scrollCue: playback.scrollCue, canSeek: canSeek, isPresented: isPresented,
                    isPlaying: isPlaying, immersive: immersive,
                    reduceMotion: reduceMotion, increasedContrast: contrast == .increased,
                    playbackTime: {
                        PlaybackLyricsTiming.presentationTime(at: clock.lyricPresentationTime(isPlaying: isPlaying))
                    }, seek: seek)
            }
        }
    }
}
