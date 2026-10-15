import SwiftUI

struct PlaybackLyricsView: View {
    @ObservedObject var player: PlaybackModel
    @State private var loadedFile: URL?
    @State private var lyrics: String?
    @State private var loading = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("歌词").font(.headline)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            Divider()
            if let file = player.file {
                if loading || loadedFile != file {
                    ProgressView("读取歌词…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let lyrics {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(player.title(for: file)).font(.headline)
                                if let metadata = player.metadata[file] {
                                    Text(metadata.artist).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            Text(lyrics)
                                .font(.system(size: 17, weight: .medium))
                                .lineSpacing(8)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                    }
                    .id(file)
                } else {
                    placeholder("此音频文件未内嵌歌词")
                }
            } else {
                placeholder("选择歌曲以查看歌词")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: player.file) {
            let file = player.file
            lyrics = nil
            loadedFile = nil
            loading = file != nil
            guard let file else { return }
            let text = try? await PlaybackLyricsReader.read(file)
            guard !Task.isCancelled, player.file == file else { return }
            lyrics = text
            loadedFile = file
            loading = false
        }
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
