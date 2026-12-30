import SwiftUI

struct AtmosDecodePanels: View {
    @ObservedObject var model: ConversionModel
    let showsOtherDecoders: Bool
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("decodePanelNameStyle") private var nameStyle: NameStyle = .common
    @AppStorage("decodePanelOrder") private var savedPanelOrder = ""

    private var showsChineseNames: Bool { locale.language.languageCode?.identifier == "zh" }

    private var displayedNameStyle: NameStyle {
        if nameStyle == .chinese && !showsChineseNames { return .common }
        return nameStyle
    }

    private enum NameStyle: String {
        case format, marketing, common, chinese

        func title(for format: AtmosQueueFormat) -> String {
            switch self {
            case .format: format.formatName
            case .marketing: format.marketingName
            case .chinese:
                switch format {
                case .eac3JOC: "有损杜比全景声"
                case .mlpFBA16: "无损杜比全景声"
                case .ac4L3L4: "AC-4 全景声"
                case .ac3: "杜比数字"
                case .eac3: "杜比数字+"
                case .mlpFBA: "杜比无损"
                case .ac4IMS: "AC-4 沉浸式立体声"
                case .ac4: "AC-4 声道型"
                case .ac4PBDE: "AC-4 多呈现"
                }
            case .common:
                switch format {
                case .mlpFBA: "TrueHD"
                case .mlpFBA16: "TrueHD with Atmos"
                case .eac3JOC: "E-AC-3 JOC / DD+JOC"
                case .ac4: "AC-4 声道型"
                case .ac4IMS: "AC-4 IMS"
                case .ac4L3L4: "AC-4 L3/L4"
                case .ac4PBDE: "AC-4 多呈现"
                default: format.formatName
                }
            }
        }
    }

    private var decodePanelOrder: [AtmosQueueFormat] {
        let defaults: [AtmosQueueFormat] = [
            .eac3JOC, .mlpFBA16, .ac4L3L4,
            .ac3, .eac3, .mlpFBA,
            .ac4IMS, .ac4, .ac4PBDE
        ]
        let saved = savedPanelOrder.split(separator: ",").compactMap {
            AtmosQueueFormat(rawValue: String($0))
        }
        var seen = Set<AtmosQueueFormat>()
        return (saved + defaults).filter { seen.insert($0).inserted }
    }

    @State private var decodePanelFrames: [AtmosQueueFormat: CGRect] = [:]
    @State private var decodePanelDrag: DecodePanelDrag?
    private struct DecodePanelDrag {
        let format: AtmosQueueFormat
        let translation: CGSize
        let destination: Int?
    }
    @State private var collapsedDecodePanels = Set(AtmosQueueFormat.allCases)

    var body: some View {
        let selectedItem = model.queueItems.first { $0.id == model.selectedQueueItemID }
        let matches = selectedItem.map(AtmosQueueFormat.matches(for:)) ?? []
        let primaryMatch = selectedItem.flatMap(AtmosQueueFormat.init).flatMap { matches.contains($0) ? $0 : nil }
            ?? decodePanelOrder.first { matches.contains($0) }
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("解码设置")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .fixedSize()
                Spacer(minLength: 8)
                let selection = Binding(get: { displayedNameStyle }, set: { nameStyle = $0 })
                let names = Picker("模块名称", selection: selection) {
                    if showsChineseNames { Text(verbatim: "中文常用").tag(NameStyle.chinese) }
                    Text("常用名").tag(NameStyle.common)
                    Text("格式名").tag(NameStyle.format)
                    Text("传播名").tag(NameStyle.marketing)
                }
                .labelsHidden()
                ViewThatFits(in: .horizontal) {
                    names.pickerStyle(.segmented).fixedSize()
                    names.pickerStyle(.menu).fixedSize()
                }
                .frame(maxWidth: 320, alignment: .trailing)

                let allCollapsed = collapsedDecodePanels.count == AtmosQueueFormat.allCases.count
                Button(LocalizedStringKey(allCollapsed ? "全部展开" : "全部折叠")) {
                    withAnimation(decodePanelAnimation) {
                        collapsedDecodePanels = allCollapsed ? [] : Set(AtmosQueueFormat.allCases)
                    }
                }
                .fixedSize()
                .transaction { $0.animation = nil }
            }
            DecodePanelLayout {
                ForEach(decodePanelOrder, id: \.self) { format in
                    decodeFormatSection(format)
                        .overlay {
                            RoundedRectangle(cornerRadius: 16)
                                .strokeBorder(Color.accentColor, lineWidth: 2)
                                .opacity(primaryMatch == format ? 1 : 0)
                                .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: primaryMatch)
                                .allowsHitTesting(false)
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .offset(neighborOffset(format))
                        .animation(neighborAnimation, value: neighborOffset(format))
                        .offset(decodePanelDrag?.format == format ? decodePanelDrag?.translation ?? .zero : .zero)
                        .zIndex(decodePanelDrag?.format == format ? 1 : 0)
                        .background {
                            Color.clear.onGeometryChange(for: CGRect.self) {
                                $0.frame(in: .named("decodePanels"))
                            } action: { decodePanelFrames[format] = $0 }
                        }
                }
            }
            .coordinateSpace(name: "decodePanels")
        }
    }

    private func decodeFormatSection(_ format: AtmosQueueFormat) -> some View {
        let collapsed = collapsedDecodePanels.contains(format)
        let profile = Binding(
            get: { model.decodeProfiles[format] ?? AtmosDecodeProfile() },
            set: { model.decodeProfiles[format] = $0 }
        )
        return VStack(alignment: .leading, spacing: 0) {
            AtmosDecodeDisclosureButton(title: displayedNameStyle.title(for: format), isExpanded: !collapsed, showsDragHandle: true) {
                if collapsed { collapsedDecodePanels.remove(format) }
                else { collapsedDecodePanels.insert(format) }
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named("decodePanels"))
                    .onChanged { value in
                        decodePanelDrag = DecodePanelDrag(
                            format: format,
                            translation: value.translation,
                            destination: decodePanelDestination(format, translation: value.translation)
                        )
                    }
                    .onEnded { value in
                        if let from = decodePanelOrder.firstIndex(of: format),
                           let to = decodePanelDestination(format, translation: value.translation),
                           from != to {
                            withAnimation(decodePanelAnimation) {
                                var order = decodePanelOrder
                                order.move(fromOffsets: IndexSet(integer: from), toOffset: from < to ? to + 1 : to)
                                savedPanelOrder = order.map(\.rawValue).joined(separator: ",")
                                decodePanelDrag = nil
                            }
                        } else {
                            withAnimation(decodePanelAnimation) { decodePanelDrag = nil }
                        }
                    }
            )
            DecodeDisclosureBody(expanded: !collapsed) {
                VStack(alignment: .leading, spacing: 0) {
                    AtmosDecodeCardDivider()
                    VStack(alignment: .leading, spacing: 8) {
                        switch format {
                        case .eac3JOC:
                            VStack(alignment: .leading, spacing: 4) {
                                decodeOptionMenu(title: "对象解码", selection: profile.objectDecoder,
                                    items: ADMEngineMenuOption.menuOptions(showingOtherDecoders: showsOtherDecoders)
                                        .filter { !$0.isAC4Engine }.map { ($0, $0.rawValue) })
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                decodeOptionMenu(title: "扬声器布局渲染", selection: profile.renderer,
                                    items: RenderEngine.speakerOptions(showingOtherDecoders: showsOtherDecoders).map { ($0, $0.title) })
                            }
                            VStack(alignment: .leading, spacing: 4) {
                            decodeLayoutMenu(selection: profile.layout,
                                layouts: RenderLayout.supported)
                            }
                        case .mlpFBA, .mlpFBA16:
                            if format == .mlpFBA16 {
                                fixedDecodeOption("对象解码", value: RenderEngine.dolbyTrueHD.title)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                fixedDecodeOption("扬声器布局渲染", value: RenderEngine.dolbyTrueHD.title)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                if format == .mlpFBA {
                                    let layouts = AtmosQueueFormat.trueHDLayouts
                                    let selection = Binding(
                                        get: { layouts.first { $0.name == profile.layout.wrappedValue.name }
                                            ?? layouts.first { $0.name == "7.1" } ?? layouts[0] },
                                        set: { profile.layout.wrappedValue = $0 }
                                    )
                                    decodeLayoutMenu(selection: selection, layouts: layouts)
                                } else {
                                    decodeLayoutMenu(selection: profile.layout, layouts: RenderLayout.supported)
                                }
                            }
                        case .ac4IMS:
                            VStack(alignment: .leading, spacing: 4) {
                                fixedDecodeOption("扬声器布局渲染", value: RenderEngine.dolbyAC4IMS.title)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                fixedDecodeOption("渲染布局", value: "2.0")
                            }
                        case .ac4, .ac4PBDE, .ac4L3L4:
                            fixedDecodeOption("对象解码", value: format == .ac4L3L4 ? "Dolby AC-4" : "自动识别 A-JOC")
                            if profile.layout.wrappedValue.name == "9.1.6" && format != .ac4IMS {
                                decodeOptionMenu(title: "扬声器布局渲染", selection: profile.ac4SpeakerRenderer,
                                                 items: [(.ajoctest, "ajoctest"), (.dolbyAC4, "Dolby AC-4")])
                            } else {
                                fixedDecodeOption("扬声器布局渲染", value: "Dolby AC-4")
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                decodeLayoutMenu(selection: profile.layout, layouts: RenderLayout.supported)
                            }
                            if format != .ac4L3L4 {
                                fixedDecodeOption("导出呈现", value: format == .ac4PBDE ? "跟随队列选择" : "第一呈现")
                            }
                        case .eac3:
                            fixedDecodeOption("扬声器布局渲染", value: RenderEngine.dolbyReferencePlayer.title)
                            let layouts = AtmosQueueFormat.standardSurroundLayouts
                            let selection = Binding<String>(
                                get: { profile.wrappedValue.automaticEAC3Layout ? "auto" : profile.layout.wrappedValue.name },
                                set: { name in
                                    var updated = profile.wrappedValue
                                    updated.automaticEAC3Layout = name == "auto"
                                    if let layout = layouts.first(where: { $0.name == name }) { updated.layout = layout }
                                    profile.wrappedValue = updated
                                }
                            )
                            decodeOptionMenu(title: "渲染布局", selection: selection,
                                items: [("auto", "自动（最高 7.1）")] + layouts.map { ($0.name, $0.name) })
                        case .ac3:
                            VStack(alignment: .leading, spacing: 4) {
                                fixedDecodeOption("扬声器布局渲染", value: RenderEngine.dolbyReferencePlayer.title)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                let layouts = AtmosQueueFormat.standardSurroundLayouts
                                let selection = Binding(
                                    get: { layouts.first { $0.name == profile.layout.wrappedValue.name } ?? layouts[layouts.count - 1] },
                                    set: { profile.layout.wrappedValue = $0 }
                                )
                                decodeLayoutMenu(selection: selection, layouts: layouts)
                            }
                        }
                    }
                    .disabled(model.canCancelRender)
                }
            }
        }
        .atmosDecodeCard()
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func decodePanelDestination(_ format: AtmosQueueFormat, translation: CGSize) -> Int? {
        guard let frame = decodePanelFrames[format] else { return nil }
        let center = CGPoint(x: frame.midX + translation.width, y: frame.minY + translation.height)
        let measuredIndices = decodePanelOrder.indices.filter { decodePanelFrames[decodePanelOrder[$0]] != nil }
        func distance(to index: Int) -> CGFloat {
            guard let slot = decodePanelFrames[decodePanelOrder[index]] else { return .infinity }
            return hypot(slot.midX - center.x, slot.minY - center.y)
        }
        return measuredIndices.min { distance(to: $0) < distance(to: $1) }
    }

    private func neighborOffset(_ format: AtmosQueueFormat) -> CGSize {
        guard let drag = decodePanelDrag else { return .zero }
        guard let destination = drag.destination,
              let source = decodePanelOrder.firstIndex(of: drag.format),
              let index = decodePanelOrder.firstIndex(of: format),
              let frame = decodePanelFrames[format] else { return .zero }

        let slot: Int
        if source < index && index <= destination {
            slot = index - 1
        } else if destination <= index && index < source {
            slot = index + 1
        } else {
            return .zero
        }
        guard let target = decodePanelFrames[decodePanelOrder[slot]] else { return .zero }
        return CGSize(width: target.minX - frame.minX, height: target.minY - frame.minY)
    }

    private var neighborAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.18)
    }

    private var decodePanelAnimation: Animation? {
        atmosDecodeDisclosureAnimation(reduceMotion: reduceMotion)
    }

    private func decodeOptionMenu<Value: Hashable>(
        title: String, selection: Binding<Value>, items: [(Value, String)]
    ) -> some View {
        HStack(spacing: 6) {
            Text(LocalizedStringKey(title))
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 0)
            TrailingMenuPicker(title: title, selection: selection, items: items, controlSize: .small)
        }
    }

    private func fixedDecodeOption(_ title: String, value: String) -> some View {
        decodeOptionMenu(title: title, selection: .constant(value), items: [(value, value)])
    }


    private func decodeLayoutMenu(selection: Binding<RenderLayout>, layouts: [RenderLayout]) -> some View {
        decodeOptionMenu(title: "渲染布局", selection: selection,
            items: layouts.map { ($0, $0.name) })
    }
}

extension View {
    func atmosDecodeCard(highlighted: Bool = false) -> some View {
        self
            .padding(AtmosDecodeCardDivider.inset)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(highlighted ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(highlighted ? Color.accentColor : Color.primary.opacity(0.10),
                                  lineWidth: highlighted ? 2 : 1)
                    .allowsHitTesting(false)
            }
    }
}

struct AtmosDecodeCardDivider: View {
    static let inset: CGFloat = 12

    var body: some View {
        Divider().padding(.vertical, Self.inset)
    }
}

func atmosDecodeDisclosureAnimation(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : .spring(response: 0.46, dampingFraction: 0.88, blendDuration: 0.12)
}

struct AtmosDecodeDisclosureButton: View {
    let title: String
    let isExpanded: Bool
    var showsDragHandle = false
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(atmosDecodeDisclosureAnimation(reduceMotion: reduceMotion), action)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .animation(atmosDecodeDisclosureAnimation(reduceMotion: reduceMotion), value: isExpanded)
                Text(LocalizedStringKey(title))
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                if showsDragHandle {
                    Spacer(minLength: 2)
                    Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                }
            }
            .font(.body)
            .frame(minHeight: 18, alignment: .leading)
            .offset(y: isExpanded ? 0 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct DecodeSelectionBounds<ID: Hashable>: PreferenceKey {
    static var defaultValue: [ID: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [ID: Anchor<CGRect>], nextValue: () -> [ID: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

extension View {
    func decodeSelectionOutline<ID: Hashable>(_ selection: ID?, radius: CGFloat, lineWidth: CGFloat,
                                               reduceMotion: Bool) -> some View {
        overlayPreferenceValue(DecodeSelectionBounds<ID>.self) { anchors in
            GeometryReader { proxy in
                let bounds = selection.flatMap { anchors[$0] }.map { proxy[$0] }
                let frame = bounds ?? .zero
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(Color.accentColor, lineWidth: lineWidth)
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                    .opacity(bounds == nil ? 0 : 1)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: frame)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
