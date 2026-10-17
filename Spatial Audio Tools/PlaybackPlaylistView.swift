import SwiftUI
import UniformTypeIdentifiers

struct PlaybackPlaylistView: View {
    @ObservedObject var player: PlaybackModel
    @Binding var isPresented: Bool
    @State private var dropTargeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("播放列表").font(.headline)
                Text("\(player.files.count)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("清除", action: player.clearPlaylist)
                    .help("清除播放列表，保留源文件")
                    .disabled(player.files.isEmpty)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider()
            if player.files.isEmpty {
                Button(action: player.chooseFile) {
                    VStack(spacing: 12) {
                        Image(systemName: "music.note.list").font(.system(size: 30)).foregroundStyle(.secondary)
                        Text("点击添加或拖入音频").font(.headline)
                        Text("支持音频文件与文件夹").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("点击添加或拖入音频")
            } else {
                GeometryReader { geometry in
                    ScrollView {
                        VStack(spacing: 0) {
                            LazyVStack(spacing: 2) {
                                ForEach(player.files, id: \.self) { url in
                                    PlaybackPlaylistRow(player: player, url: url)
                                        .transition(.opacity)
                                }
                            }
                            .padding(8)

                            Button(action: player.chooseFile) {
                                Color.clear
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .frame(minHeight: 44, maxHeight: .infinity)
                            .accessibilityLabel("添加音频文件")
                        }
                        .frame(minHeight: geometry.size.height, alignment: .top)
                    }
                }
            }
            if player.isImporting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取曲目信息…").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: player.files)
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: player.isImporting)
        .overlay {
            if dropTargeted {
                Rectangle().fill(Color.accentColor.opacity(0.1))
                    .overlay(Rectangle().strokeBorder(Color.accentColor, lineWidth: 2))
                    .allowsHitTesting(false)
            }
        }
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: dropTargeted)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            guard !providers.isEmpty else { return false }
            Task { @MainActor in
                var urls: [URL] = []
                for provider in providers {
                    if let url = await droppedURL(from: provider) { urls.append(url) }
                }
                player.addFiles(urls)
            }
            return true
        }
    }

    private func droppedURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                continuation.resume(returning: url)
            }
        }
    }
}

private struct PlaybackPlaylistRow: View {
    @ObservedObject var player: PlaybackModel
    let url: URL
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let deleteAreaWidth: CGFloat = 40

    var body: some View {
        HStack(spacing: 8) {
            Button { player.select(url) } label: {
                trackLabel
            }
            .buttonStyle(.plain)
            .help(player.metadata[url].map { "\($0.title) · \($0.artist)\($0.album.isEmpty ? "" : " · \($0.album)")" } ?? url.lastPathComponent)
            Button { player.remove(url) } label: {
                deleteIcon
            }
            .buttonStyle(.borderless)
            .help("从播放列表移除，保留源文件")
            .accessibilityLabel("从播放列表移除 \(player.title(for: url))")
        }
        .padding(8)
        .background(player.file == url ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: player.file == url)
        .overlay {
            PlaylistTrackDragSource(url: url, excludedTrailingWidth: deleteAreaWidth,
                                    onSelect: { player.select(url) }, preview: dragPreview)
                .padding(.trailing, deleteAreaWidth)
                .accessibilityHidden(true)
        }
    }

    private var deleteIcon: some View {
        Image(systemName: "trash").foregroundStyle(.secondary)
            .frame(width: 24, height: 36)
    }

    private func dragPreview(size: CGSize, scale: CGFloat) -> NSImage? {
        let card = HStack(spacing: 8) {
            trackLabel
            deleteIcon
        }
        .padding(8)
        .frame(width: size.width, height: size.height)
        .background {
            RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.accentColor.opacity(player.file == url ? 0.12 : 0))
                }
        }
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.2)))
        .environment(\.colorScheme, colorScheme)
        let renderer = ImageRenderer(content: card)
        renderer.scale = scale
        guard let image = renderer.cgImage else { return nil }
        return NSImage(cgImage: image, size: size)
    }

    private var trackLabel: some View {
        HStack(spacing: 10) {
            Group {
                if let image = player.artwork[url] {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    ZStack {
                        Color.secondary.opacity(0.1)
                        Image(systemName: "music.note").foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel("专辑封面")
            VStack(alignment: .leading, spacing: 4) {
                Text(player.title(for: url)).font(.body.weight(.medium)).lineLimit(1)
                let info = player.metadata[url]
                Text(info.map { $0.album.isEmpty ? $0.artist : "\($0.artist) · \($0.album)" } ?? "正在读取…")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(player.metadata[url]?.durationText ?? "--:--")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}
