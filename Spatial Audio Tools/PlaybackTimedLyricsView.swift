import Combine
import SwiftUI

@MainActor
private final class LyricsPlaybackState: ObservableObject {
    @Published private var cues: CueState
    var activeCue: Int? { cues.active }
    var scrollCue: Int? { cues.scroll }
    private var subscription: AnyCancellable?

    init(clock: PlaybackClockState, document: PlaybackLyricsDocument, preDelay: TimeInterval) {
        cues = CueState(active: document.activeCueIndex(at: clock.elapsed),
                        scroll: document.scrollCueIndex(at: clock.elapsed, preDelay: preDelay))
        subscription = clock.$elapsed
            .map { elapsed in
                CueState(active: document.activeCueIndex(at: elapsed),
                         scroll: document.scrollCueIndex(at: elapsed, preDelay: preDelay))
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
    let seek: (Double) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @StateObject private var playback: LyricsPlaybackState
    var isPresented = true

    init(document: PlaybackLyricsDocument, clock: PlaybackClockState, canSeek: Bool,
         isPresented: Bool = true, seek: @escaping (Double) -> Void) {
        self.document = document
        self.clock = clock
        self.canSeek = canSeek
        self.isPresented = isPresented
        self.seek = seek
        self._playback = StateObject(wrappedValue: LyricsPlaybackState(clock: clock, document: document,
                                                                        preDelay: 0.50))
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
                    .font(.system(size: PlaybackLyricsTypography.fontSize(for: geometry.size.width), weight: .heavy))
                    .padding(.horizontal, 24)
                    .padding(.top, geometry.size.height * 0.06)
                }
                .scrollIndicators(.hidden)
            } else {
                PlaybackLyricsSurface(document: document, activeCue: playback.activeCue,
                    scrollCue: playback.scrollCue, canSeek: canSeek, isPresented: isPresented,
                    reduceMotion: reduceMotion, increasedContrast: contrast == .increased, seek: seek)
            }
        }
    }
}
