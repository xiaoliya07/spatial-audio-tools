import SwiftUI

struct PlaybackLyricsView: View {
    @ObservedObject var player: PlaybackModel
    var isPresented = true
    var immersive = false
    var onAnnotationsLoaded: ((URL, PlaybackLyricsAnnotations) -> Void)?
    @AppStorage("playbackLyricsShowsTranslation") private var showsTranslation = true
    @AppStorage("playbackLyricsShowsPronunciation") private var showsPronunciation = true
    @State private var sidecarRevision = 0
    @State private var loadedFile: URL?
    @State private var lyrics: PlaybackLyricsDocument?
    @State private var loading = false
    @State private var annotations = PlaybackLyricsAnnotations()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct LyricsSource: Equatable {
        let file: URL?
        let downloadedText: String?
        let syncedText: String?
        let hasMetadata: Bool
        let revision: Int
    }

    var body: some View {
        let file = player.file
        let metadata = file.flatMap { player.metadata[$0] }
        let source = LyricsSource(file: file, downloadedText: file.flatMap {
            player.downloadedLyrics[$0.standardizedFileURL]
        }, syncedText: file.flatMap { player.syncedLyrics[$0.standardizedFileURL] }, hasMetadata: metadata != nil, revision: sidecarRevision)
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
                    placeholder(player.appleMusicLyricsErrorFile == file.standardizedFileURL
                                ? "歌词服务暂不可用（/lyrics 502）"
                                : "未找到可用歌词")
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
        .padding(.bottom, immersive ? 0 : 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomTrailing) {
            if !immersive {
                PlaybackLyricsLanguageButton(
                    annotations: loadedFile == player.file ? annotations : .init(),
                    immersive: false
                )
                .padding(.trailing, 20)
                .padding(.bottom, 12)
            }
        }
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: loading)
        .task(id: isPresented ? file : nil) {
            guard isPresented, let file, file.isFileURL else { return }
            let descriptor = open(file.deletingLastPathComponent().path, O_EVTONLY)
            guard descriptor >= 0 else { return }
            let watcher = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor, eventMask: .write, queue: .main)
            watcher.setCancelHandler { close(descriptor) }
            let changes = AsyncStream<Void>(bufferingPolicy: .bufferingNewest(1)) { continuation in
                watcher.setEventHandler { continuation.yield(()) }
            }
            watcher.resume()
            defer { watcher.cancel() }
            var previous = await PlaybackLyricsReader.sidecarStamp(file)
            for await _ in changes {
                try? await Task.sleep(for: .milliseconds(150))
                let current = await PlaybackLyricsReader.sidecarStamp(file)
                guard !Task.isCancelled else { return }
                if previous != current {
                    previous = current
                    sidecarRevision += 1
                }
            }
        }
        .task(id: source) {
            let file = source.file
            if loadedFile != file {
                lyrics = nil
                loadedFile = nil
                loading = file != nil
            }
            guard let file else { return }
            var text = source.syncedText
            if text == nil { text = try? await PlaybackLyricsReader.readSidecar(file) }
            guard !Task.isCancelled else { return }
            if text == nil { text = source.downloadedText }
            if text == nil { text = try? await PlaybackLyricsReader.readFallback(file) }
            guard !Task.isCancelled, player.file == file else { return }

            let local = text.map(PlaybackLyricsDocument.init)
            let localAnnotations = PlaybackLyricsAnnotations(document: local)
            let hasWordTiming = local?.cues.contains { !$0.words.isEmpty } ?? false
            lyrics = local
            annotations = localAnnotations
            onAnnotationsLoaded?(file, annotations)
            loadedFile = file
            loading = false

            if source.syncedText == nil, source.downloadedText == nil,
               !hasWordTiming || !localAnnotations.translation || !localAnnotations.pronunciation,
               let online = await onlineLyrics(for: file, metadata: metadata),
               !Task.isCancelled, player.file == file {
                let document = PlaybackLyricsDocument(online)
                let onlineAnnotations = PlaybackLyricsAnnotations(document: document)
                let onlineHasWordTiming = document.cues.contains { !$0.words.isEmpty }
                let addsAnnotations = (onlineAnnotations.translation && !localAnnotations.translation)
                    || (onlineAnnotations.pronunciation && !localAnnotations.pronunciation)
                if text == nil || (!hasWordTiming && onlineHasWordTiming)
                    || (addsAnnotations && (!hasWordTiming || onlineHasWordTiming)) {
                    lyrics = document
                    annotations = onlineAnnotations
                    onAnnotationsLoaded?(file, annotations)
                    MusicLyricsCache.store(online, for: file)
                }
            }
        }
    }

    private func onlineLyrics(for file: URL, metadata: PlaybackTrackMetadata?) async -> String? {
        if let cached = MusicLyricsCache.text(for: file) { return cached }
        guard let metadata else { return nil }
        return await MusicPlaybackBridge.shared.lyricsForLocalFile(file, metadata: metadata)
    }

    private func documentWithCredits(_ lyrics: PlaybackLyricsDocument, file: URL) -> PlaybackLyricsDocument {
        var document = lyrics.showingAnnotations(translation: showsTranslation, pronunciation: showsPronunciation)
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

struct PlaybackLyricsAnnotations {
    let translation: Bool
    let pronunciation: Bool

    init(document: PlaybackLyricsDocument? = nil) {
        translation = document?.cues.contains { !$0.translation.isEmpty || !$0.backgroundTranslation.isEmpty } ?? false
        pronunciation = document?.cues.contains { !$0.pronunciation.isEmpty || !$0.backgroundPronunciation.isEmpty } ?? false
    }
}

struct PlaybackLyricsLanguageButton: View {
    let annotations: PlaybackLyricsAnnotations
    let immersive: Bool

    @AppStorage("playbackLyricsShowsTranslation") private var showsTranslation = true
    @AppStorage("playbackLyricsShowsPronunciation") private var showsPronunciation = true
    @State private var showsMenu = false

    private var hasVisibleAnnotations: Bool {
        (annotations.translation && showsTranslation) || (annotations.pronunciation && showsPronunciation)
    }

    var body: some View {
        Button {
            showsMenu.toggle()
        } label: {
            Image(systemName: "character.bubble")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(immersive ? (hasVisibleAnnotations ? Color(white: 0.18) : .white.opacity(0.9)) : Color.primary)
                .frame(width: 32, height: 32)
                .background {
                    if immersive && hasVisibleAnnotations { Circle().fill(.white.opacity(0.85)) }
                }
                .contentShape(Circle())
        }
        .buttonStyle(AppPressButtonStyle())
        .accessibilityLabel("歌词语言")
        .help("歌词翻译和发音")
        .popover(isPresented: $showsMenu, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    showsTranslation.toggle()
                    showsMenu = false
                } label: {
                    Label(annotations.translation ? (showsTranslation ? "隐藏翻译" : "显示翻译") : "未加载到翻译",
                          systemImage: showsTranslation && annotations.translation ? "character.bubble.fill" : "character.bubble")
                }
                .disabled(!annotations.translation)
                Button {
                    showsPronunciation.toggle()
                    showsMenu = false
                } label: {
                    Label(annotations.pronunciation ? (showsPronunciation ? "隐藏发音" : "显示发音") : "未加载到发音标注",
                          systemImage: showsPronunciation && annotations.pronunciation ? "text.bubble.fill" : "text.bubble")
                }
                .disabled(!annotations.pronunciation)
            }
            .buttonStyle(.borderless)
            .frame(minWidth: 110, alignment: .leading)
            .padding(12)
        }
    }
}
