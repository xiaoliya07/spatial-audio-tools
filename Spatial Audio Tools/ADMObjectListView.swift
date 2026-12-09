import SwiftUI

private struct ObjectControlKey: Hashable {
    let id: String
    let solo: Bool
}
private struct ObjectControlFrames: PreferenceKey {
    static let defaultValue: [ObjectControlKey: CGRect] = [:]
    static func reduce(value: inout [ObjectControlKey: CGRect], nextValue: () -> [ObjectControlKey: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct ADMObjectListView: View {
    private enum Group: String, CaseIterable { case bed = "声床", object = "对象" }
    @ObservedObject var state: ADMMonitorState
    var monitorStyle: ObjectMonitorStyle = .logicPro
    var showsObjectColors = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frames: [ObjectControlKey: CGRect] = [:]
    @State private var dragValue: Bool?
    @State private var dragSolo = false
    @State private var visited: Set<String> = []
    @State private var group = Group.object
    private var rows: [ADMObjectPosition] { group == .bed ? state.bedRows : state.positions }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    ForEach(Group.allCases, id: \.self) { item in
                        Button { group = item } label: {
                            Text(item.rawValue)
                                .frame(maxWidth: .infinity, minHeight: 24)
                                .foregroundStyle(group == item ? Color.white : Color.primary)
                                .background(group == item ? Color.accentColor : .clear,
                                            in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(item.rawValue)
                        .accessibilityValue(group == item ? "已选择" : "未选择")
                    }
                }
                .padding(2)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                .frame(width: 180)
                Spacer(minLength: 0)
            }
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, object in
                        HStack(spacing: 6) {
                            Text("\(group == .bed ? index + 1 : object.ordinal)").font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary).frame(width: 20, alignment: .trailing)
                            objectMeter(state.displayLevels[object.id] ?? 0)
                            Text(displayName(object.name, ordinal: object.ordinal)).font(.system(size: 11)).lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading).help(object.name)
                            if group == .object {
                                ADMObjectXYView(object: object, color: Color(nsColor:
                                    ADMObjectColors.monitorColor(object.ordinal,
                                        rendererRoom: monitorStyle.usesRendererRoom, rainbow: showsObjectColors,
                                        level: state.displayLevels[object.id] ?? object.level,
                                        muted: object.bedMuted, dark: colorScheme == .dark)))
                            } else {
                                Color.clear.frame(width: 24, height: 24)
                            }
                            control(object, solo: false)
                            control(object, solo: true)
                        }
                        .frame(height: 27)
                        .accessibilityElement(children: .contain)
                    }
                }
                .padding(.trailing, 3)
            }
            .id(group)
            .coordinateSpace(name: "objectControls")
            .onPreferenceChange(ObjectControlFrames.self) { frames = $0 }
            .overlay {
                if rows.isEmpty {
                    Text(group == .bed ? "没有声床轨道" : "解码后显示对象").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
    }

    private func displayName(_ name: String, ordinal: Int) -> String {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return "未命名轨道" }
        let lower = normalized.lowercased()
        if lower.contains("ac-4") || lower.contains("full object") || lower == "object" {
            return "Object \(ordinal)"
        }
        return normalized.replacingOccurrences(of: "OpenJOC Reconstructed JOC Object ", with: "Object ")
            .replacingOccurrences(of: "OpenJOC Reconstructed Signal ", with: "Signal ")
    }

    private func objectMeter(_ value: Float) -> some View {
        let db = value > 0 ? max(-60, 20 * log10(value)) : -60
        return GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Color.primary.opacity(0.09)
                Rectangle().fill(db >= -6 ? Color.red : db >= -20 ? .yellow : .green)
                    .frame(height: CGFloat((db + 60) / 60) * geometry.size.height)
            }
        }
        .frame(width: 5, height: 24)
        .clipShape(RoundedRectangle(cornerRadius: 1))
        .accessibilityLabel("对象电平 \(Int(db)) dBFS")
    }

    private func control(_ object: ADMObjectPosition, solo: Bool) -> some View {
        let active = state.controlIsActive(object.id, soloMode: solo)
        return Button {
            state.setObject(object.id, soloMode: solo, enabled: !active)
        } label: {
            Text(solo ? "S" : "M").font(.system(size: 12, weight: .medium))
                .foregroundStyle(active ? Color.black : Color.secondary)
                .frame(width: 22, height: 22)
                .background(active ? (solo ? Color.yellow : Color.red) : Color.primary.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .disabled(state.isAutomaticallyMuted(object.id))
        .accessibilityLabel("\(object.name) \(solo ? "独奏" : "静音")")
        .accessibilityValue(active ? "已启用" : "未启用")
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: active)
        .background(GeometryReader { geometry in
            Color.clear.preference(key: ObjectControlFrames.self,
                                   value: [ObjectControlKey(id: object.id, solo: solo): geometry.frame(in: .named("objectControls"))])
        })
        .simultaneousGesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("objectControls"))
            .onChanged { value in
                if dragValue == nil {
                    dragSolo = solo; dragValue = !active; visited = []
                }
                guard let dragValue else { return }
                let y0 = min(value.startLocation.y, value.location.y), y1 = max(value.startLocation.y, value.location.y)
                for item in rows {
                    guard let frame = frames[ObjectControlKey(id: item.id, solo: dragSolo)],
                          frame.maxY >= y0, frame.minY <= y1,
                          !visited.contains(item.id) else { continue }
                    state.setObject(item.id, soloMode: dragSolo, enabled: dragValue)
                    visited.insert(item.id)
                }
            }
            .onEnded { _ in dragValue = nil; visited = [] })
    }
}
