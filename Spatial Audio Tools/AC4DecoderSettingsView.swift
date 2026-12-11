import SwiftUI

struct AC4DecoderSettingsView: View {
    @Binding var options: AC4DecoderOptions
    let presentationLabels: [String]
    let activeIndex: Int
    let file: URL?

    @State private var trees: [Int: [PlaybackMetadataReader.AC4TreeNode]] = [:]
    @State private var loading = false

    private var selectedIndex: Int {
        presentationLabels.indices.contains(options.presentationIndex) ? options.presentationIndex : activeIndex
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if presentationLabels.isEmpty {
                LabeledContent("形式编号") {
                    TextField("1", value: Binding(
                        get: { options.presentationIndex + 1 },
                        set: { options.presentationIndex = min(513, max(1, $0)) - 1 }
                    ), format: .number)
                    .frame(width: 64)
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(presentationLabels.indices, id: \.self) { index in
                            Button {
                                options.presentationIndex = index
                            } label: {
                                let number = "形式#\(index + 1)"
                                let label = presentationLabels[index]
                                let prefix = "形式 #\(index + 1)"
                                Text(label.hasPrefix(prefix)
                                     ? number + label.dropFirst(prefix.count)
                                     : number + " · " + label)
                                    .lineLimit(1)
                                    .help(label)
                                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                            }
                            .buttonStyle(.bordered)
                            .tint(index == selectedIndex ? .accentColor : .secondary)
                            .accessibilityAddTraits(index == selectedIndex ? .isSelected : [])
                        }
                    }
                }
                .frame(height: min(200, CGFloat(presentationLabels.count) * 36))
            }
            Divider()

            if let nodes = trees[selectedIndex], !nodes.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        OutlineGroup(nodes, children: \.children) { node in
                            Text(node.title).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(height: min(220, CGFloat(nodes.count + nodes.reduce(0) { $0 + ($1.children?.count ?? 0) }) * 23))
                .id(selectedIndex)
            } else if loading {
                ProgressView().controlSize(.small)
            } else {
                Text("未读取到分组信息").foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 408)
        .task(id: file) {
            trees = [:]
            loading = file != nil
            guard let file else { return }
            let resources = Bundle.main.resourceURL
            let result = await Task.detached(priority: .utility) {
                PlaybackMetadataReader.ac4Trees(file, resources: resources)
            }.value
            guard !Task.isCancelled else { return }
            trees = result
            loading = false
        }
    }
}
