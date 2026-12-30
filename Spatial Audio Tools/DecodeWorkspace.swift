import SwiftUI

struct DecodeWorkspace<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20, content: content)
                .padding(.horizontal, 4)
                .padding(.vertical, 8)
                .padding(.bottom, PlaybackTransportView.contentClearance)
        }
        .frame(maxWidth: .infinity)
    }
}

struct DecodeStartButton: View {
    let cancels: Bool
    let canStart: Bool
    let reason: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(cancels ? "取消队列" : "开始解码", systemImage: cancels ? "stop.fill" : "waveform")
        }
        .workspaceButton(prominent: true)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .disabled(!cancels && !canStart)
        .help(Text(LocalizedStringKey(cancels ? "停止当前任务并取消后续队列" : (reason ?? "按列表顺序解码全部音频任务"))))
        .keyboardShortcut(.return, modifiers: .command)
        .protectsWorkspaceLogoPattern()
    }
}

struct DecodeQueueCard<Item: Identifiable, Row: View>: View where Item.ID == UUID {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var decodeQueueColumns = 1
    let items: [Item]
    let selection: UUID?
    let completed, active, pending, skipped, failed: Int
    let canClear, canClearFinished, locked: Bool
    let clear, clearFinished, choose: () -> Void
    let fullWidth: (Item) -> Bool
    @Binding var showsDecodeQueue: Bool
    @Binding var showsFullDecodeQueue: Bool
    let rowContent: (Item, CGFloat?) -> Row

    var body: some View {
        let previewRows = 4
        let cardHeight: CGFloat = 60
        let presentationHeight: CGFloat = 68
        let rowSpacing: CGFloat = 8
        let previewHeight = CGFloat(previewRows) * cardHeight + CGFloat(previewRows - 1) * rowSpacing
        return VStack(alignment: .leading, spacing: 0) {
            let compact = decodeQueueColumns == 1
            let header = compact
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(spacing: 8))
            header {
                HStack {
                    AtmosDecodeDisclosureButton(title: "处理队列", isExpanded: showsDecodeQueue) {
                        showsDecodeQueue.toggle()
                    }
                    Spacer()
                    Text("完成 \(completed) · 进行中 \(active) · 等待 \(pending)")
                        .foregroundStyle(.secondary)
                    if skipped > 0 {
                        Text("跳过 \(skipped)").foregroundStyle(.secondary)
                    }
                    if failed > 0 {
                        Text("失败 \(failed)")
                            .foregroundStyle(.red)
                    }
                }
                HStack(spacing: 8) {
                    Button("清除列表", action: clear)
                        .buttonStyle(DecodeQueueButtonStyle())
                        .disabled(!canClear)
                    Button("清除已完成", action: clearFinished)
                        .buttonStyle(DecodeQueueButtonStyle())
                        .disabled(!canClearFinished)
                    Button(showsFullDecodeQueue && showsDecodeQueue ? "收起列表" : "展开列表") {
                        withAnimation(atmosDecodeDisclosureAnimation(reduceMotion: reduceMotion)) {
                            showsFullDecodeQueue = !showsDecodeQueue || !showsFullDecodeQueue
                            showsDecodeQueue = true
                        }
                    }
                    .buttonStyle(DecodeQueueButtonStyle())
                    .disabled(items.isEmpty)
                    .transaction { $0.animation = nil }
                }
            }
            .controlSize(.small)
            .protectsWorkspaceLogoPattern()
            DecodeDisclosureLayout(progress: showsDecodeQueue ? 1 : 0) {
                VStack(alignment: .leading, spacing: 0) {
                    AtmosDecodeCardDivider()
                    Group {
                        if items.isEmpty {
                            Button(action: choose) {
                                VStack(spacing: 8) {
                                    Text("拖入文件或文件夹，或点击此处添加")
                                        .font(.title3.weight(.medium))
                                    Text("自动识别音频格式")
                                        .foregroundStyle(.secondary)
                                }
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                                .frame(height: previewHeight)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(locked)
                        } else {
                            let columns = showsFullDecodeQueue ? decodeQueueColumns : min(2, decodeQueueColumns)
                            let rows = decodeQueueRows(columns: columns)
                            let contentHeight = rows.reduce(CGFloat.zero) { height, row in
                                height + (row.items.first.map(fullWidth) == true ? presentationHeight : cardHeight)
                            } + CGFloat(max(0, rows.count - 1)) * rowSpacing
                            let grid = Grid(alignment: .topLeading, horizontalSpacing: 8, verticalSpacing: rowSpacing) {
                                ForEach(rows) { queueRow in
                                    let row = queueRow.items
                                    GridRow {
                                        ForEach(row) { item in
                                            rowContent(item, fullWidth(item) ? presentationHeight : cardHeight)
                                                .gridCellColumns(fullWidth(item) ? columns : 1)
                                                .transition(.opacity)
                                        }
                                        if row.count < columns && !fullWidth(row[0]) {
                                            Color.clear
                                                .gridCellColumns(columns - row.count)
                                                .gridCellUnsizedAxes(.vertical)
                                        }
                                    }
                                }
                            }
                            .modifier(ReorderableList())
                            .decodeSelectionOutline(selection, radius: 10, lineWidth: 1,
                                                    reduceMotion: reduceMotion)
                            // Keep one viewport so the grid, clipping edge and card animate together.
                            ScrollView {
                                grid
                            }
                            .modifier(QueueViewportHeight(height: showsFullDecodeQueue ? contentHeight : previewHeight))
                        }
                    }
                }
            }
            .clipped()
            .allowsHitTesting(showsDecodeQueue)
            .accessibilityHidden(!showsDecodeQueue)
        }
        .onGeometryChange(for: Int.self) {
            $0.size.width >= 900 ? 3 : ($0.size.width >= 600 ? 2 : 1)
        } action: { decodeQueueColumns = $0 }
        .atmosDecodeCard()
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .animation(atmosDecodeDisclosureAnimation(reduceMotion: reduceMotion), value: showsDecodeQueue)
        .animation(atmosDecodeDisclosureAnimation(reduceMotion: reduceMotion), value: showsFullDecodeQueue)
    }

    private struct DecodeQueueGridRow: Identifiable {
        let id: UUID
        var items: [Item]
    }

    private func decodeQueueRows(columns: Int) -> [DecodeQueueGridRow] {
        var rows: [DecodeQueueGridRow] = []
        for item in items {
            if !fullWidth(item), let last = rows.indices.last,
               rows[last].items.count < columns, rows[last].items.first.map(fullWidth) == false {
                rows[last].items.append(item)
            } else {
                rows.append(DecodeQueueGridRow(id: item.id, items: [item]))
            }
        }
        return rows
    }
}

// Lay out the enclosing card at each intermediate viewport height.
private struct QueueViewportHeight: ViewModifier, Animatable {
    var height: CGFloat
    var animatableData: CGFloat {
        get { height }
        set { height = newValue }
    }

    func body(content: Content) -> some View {
        content.frame(height: max(0, height))
    }
}

struct DecodeDisclosureBody<Content: View>: View {
    let expanded: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        DecodeDisclosureLayout(progress: expanded ? 1 : 0) {
            VStack(alignment: .leading, spacing: 0, content: content)
        }
        .clipped()
        .allowsHitTesting(expanded)
        .accessibilityHidden(!expanded)
    }
}

private struct DecodeDisclosureLayout: Layout {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: size.height * min(1, max(0, progress)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

// Measure and place each row at the same width, including during live resizing.
struct DecodePanelLayout: Layout {
    var minimum: CGFloat = 262
    var maximumColumns = 3
    var spacing: CGFloat = 12

    private func arrange(width: CGFloat, subviews: Subviews, origin: CGPoint? = nil) -> CGFloat {
        let capacity = (width + spacing) / (minimum + spacing)
        let columns = max(1, Int(min(CGFloat(maximumColumns), capacity)))
        let cell = (width + spacing) / CGFloat(columns) - spacing
        let proposal = ProposedViewSize(width: cell, height: nil)
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for (index, view) in subviews.enumerated() {
            let column = index % columns
            if index > 0 && column == 0 {
                y += rowHeight + spacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, view.sizeThatFits(proposal).height)
            if let origin {
                view.place(at: CGPoint(x: origin.x + CGFloat(column) * (cell + spacing), y: origin.y + y),
                           anchor: .topLeading, proposal: proposal)
            }
        }
        return y + rowHeight
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? minimum
        return CGSize(width: width, height: arrange(width: width, subviews: subviews))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = arrange(width: bounds.width, subviews: subviews, origin: bounds.origin)
    }
}
