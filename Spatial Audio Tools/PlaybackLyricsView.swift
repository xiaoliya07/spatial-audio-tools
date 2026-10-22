import SwiftUI

struct PlaybackLyricsView: View {
    @ObservedObject var player: PlaybackModel
    var isPresented = true
    var immersive = false
    @State private var loadedFile: URL?
    @State private var lyrics: PlaybackLyricsDocument?
    @State private var loading = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if let file = player.file {
                if loading || loadedFile != file {
                    ProgressView("读取歌词…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let lyrics {
                    PlaybackTimedLyricsView(document: documentWithCredits(lyrics, file: file), clock: player.clock,
                                            canSeek: player.duration > 0, isPlaying: player.playing && !player.paused,
                                            isPresented: isPresented, immersive: immersive, seek: player.seek)
                        .id(file)
                } else {
                    placeholder("此音频文件未内嵌歌词")
                }
            } else {
                if immersive {
                    Text("播放歌曲并在此处查看歌词。")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    placeholder("选择歌曲以查看歌词")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: loading)
        .task(id: player.file) {
            let file = player.file
            lyrics = nil
            loadedFile = nil
            loading = file != nil
            guard let file else { return }
            let text = try? await PlaybackLyricsReader.read(file)
            guard !Task.isCancelled, player.file == file else { return }
            lyrics = text.map(PlaybackLyricsDocument.init)
            loadedFile = file
            loading = false
        }
    }

    private func documentWithCredits(_ lyrics: PlaybackLyricsDocument, file: URL) -> PlaybackLyricsDocument {
        var document = lyrics
        document.productionCredits = player.metadata[file]?.lyricCredits ?? []
        return document
    }

    private func placeholder(_ text: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "quote.bubble").font(.system(size: 30))
            Text(text).font(.subheadline).multilineTextAlignment(.center)
        }
        .foregroundStyle(.secondary)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
