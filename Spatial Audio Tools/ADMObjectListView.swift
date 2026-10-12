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
    @ObservedObject var state: ADMMonitorState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frames: [ObjectControlKey: CGRect] = [:]
    @State private var dragValue: Bool?
    @State private var dragSolo = false
    @State private var visited: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    Text("声床").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.bottom, 5)
                    ForEach(Array(state.bedRows.enumerated()), id: \.element.id) { index, bed in
                        HStack(spacing: 6) {
                            Text("\(index + 1)").font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary).frame(width: 20, alignment: .trailing)
                            objectMeter(state.displayLevels[bed.id] ?? 0)
                            Text(bed.name).font(.system(size: 11)).lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            control(bed, solo: false)
                            control(bed, solo: true)
                        }
                        .frame(height: 27)
                        .accessibilityElement(children: .contain)
                    }
                    Divider().padding(.vertical, 5)
                    Text("对象").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.bottom, 5)
                    ForEach(state.positions) { object in
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color(nsColor: ADMObjectColors.color(object.ordinal, dark: colorScheme == .dark)))
                                .frame(width: 4, height: 24)
                            Text("\(object.ordinal)").font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary).frame(width: 20, alignment: .trailing)
                            objectMeter(state.displayLevels[object.id] ?? 0)
                            Text(displayName(object.name)).font(.system(size: 11)).lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading).help(object.name)
                            ADMObjectXYView(object: object, color: Color(nsColor:
                                ADMObjectColors.color(object.ordinal, dark: colorScheme == .dark)))
                            control(object, solo: false)
                            control(object, solo: true)
                        }
                        .frame(height: 27)
                        .accessibilityElement(children: .contain)
                    }
                }
                .padding(.trailing, 3)
            }
            .coordinateSpace(name: "objectControls")
            .onPreferenceChange(ObjectControlFrames.self) { frames = $0 }
            .overlay {
                if state.controlRows.isEmpty {
                    Text("解码后显示对象").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
    }

    private func displayName(_ name: String) -> String {
        name.replacingOccurrences(of: "OpenJOC Reconstructed JOC Object ", with: "Object ")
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
        let active = (solo ? state.solo : state.muted).contains(object.id)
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
        .accessibilityLabel("\(object.name) \(solo ? "独奏" : "静音")")
        .accessibilityValue(active ? "已启用" : "未启用")
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: active)
        .background(GeometryReader { geometry in
            Color.clear.preference(key: ObjectControlFrames.self,
                                   value: [ObjectControlKey(id: object.id, solo: solo): geometry.frame(in: .named("objectControls"))])
        })
        .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("objectControls"))
            .onChanged { value in
                if dragValue == nil {
                    dragSolo = solo; dragValue = !active; visited = []
                }
                guard let dragValue else { return }
                let y0 = min(value.startLocation.y, value.location.y), y1 = max(value.startLocation.y, value.location.y)
                for item in state.controlRows {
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
