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
                if player.files.count > 1 {
                    Text("拖动排序").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("清除", action: player.clearPlaylist)
                    .help("清除播放列表，保留源文件")
                    .disabled(player.files.isEmpty)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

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
                            LazyVStack(spacing: 0) {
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
        .modifier(ReorderableList())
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

    var body: some View {
        HStack(spacing: 6) {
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
            .modifier(ListReorderControls())
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .background(player.file == url ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: player.file == url)
        .modifier(ListReorderRow(itemID: url.absoluteString, url: url,
            select: { player.select(url) }, move: { target, after in
                guard let targetURL = URL(string: target) else { return }
                player.movePlaylistFile(url, to: targetURL, afterTarget: after)
            }, preview: dragPreview))
        .contextMenu {
            Button("上移", systemImage: "arrow.up") { move(by: -1) }
                .disabled(player.files.first == url)
            Button("下移", systemImage: "arrow.down") { move(by: 1) }
                .disabled(player.files.last == url)
        }
        .accessibilityAction(named: "上移") { move(by: -1) }
        .accessibilityAction(named: "下移") { move(by: 1) }
    }

    private func move(by offset: Int) {
        guard let index = player.files.firstIndex(of: url), player.files.indices.contains(index + offset) else { return }
        withAnimation(AppMotion.transition(reduceMotion: reduceMotion)) {
            player.movePlaylistFile(url, to: player.files[index + offset], afterTarget: offset > 0)
        }
    }

    private var deleteIcon: some View {
        Image(systemName: "trash").foregroundStyle(.secondary)
            .frame(width: 24, height: 36)
    }

    private func dragPreview(size: CGSize, scale: CGFloat) -> NSImage? {
        let card = trackLabel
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
        HStack(spacing: 8) {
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
            .frame(width: 34, height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .accessibilityLabel("专辑封面")
            VStack(alignment: .leading, spacing: 2) {
                Text(player.title(for: url)).font(.body.weight(.medium)).lineLimit(1)
                let info = player.metadata[url]
                Text(info.map { $0.album.isEmpty ? $0.artist : "\($0.artist) · \($0.album)" } ?? "正在读取…")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 2) {
                if let logo = formatLogo {
                    Image(logo.asset)
                        .renderingMode(.template)
                        .resizable().scaledToFit()
                        .frame(width: 24, height: 18)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(logo.label)
                        .help(logo.label)
                }
                Text(player.metadata[url]?.durationText ?? "--:--")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .fixedSize()
        }
        .contentShape(Rectangle())
    }

    private var formatLogo: (asset: String, label: String)? {
        PlaybackFormatLogo.resolve(player.metadata[url]?.playbackDisplayFormat)
    }
}
