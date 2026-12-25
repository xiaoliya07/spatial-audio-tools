import Combine
import SwiftUI

@MainActor
final class ScrollingTextSync: ObservableObject {
    private var anchor = Date()
    private var distances: [UUID: CGFloat] = [:]

    private var longestDistance: CGFloat { distances.values.max() ?? 0 }
    private var longestTravel: Double { Double(longestDistance) / Double(ScrollingText.defaultSpeed) }
    var cycleDuration: Double { longestTravel + ScrollingText.pauseDuration }

    func register(id: UUID, distance: CGFloat) { distances[id] = distance }
    func unregister(id: UUID) { distances.removeValue(forKey: id) }
    func restart() { anchor = Date() }

    func phase(at date: Date, ownDistance: CGFloat) -> (offset: CGFloat, travel: Double) {
        let travel = ownDistance / CGFloat(ScrollingText.defaultSpeed)
        guard travel > 0 else { return (0, 0) }
        let cycle = cycleDuration
        guard cycle > 0 else { return (0, travel) }
        let elapsed = max(0, date.timeIntervalSince(anchor))
        let phase = elapsed.truncatingRemainder(dividingBy: cycle)
        guard phase < travel else { return (-ownDistance, travel) }
        return (-ownDistance * CGFloat(phase / Double(travel)), travel)
    }
}

/// 单行跑马灯。同一视图树在滚动/不滚动之间不切换分支，避免重建丢失状态。
/// 不滚动时显示静态文本（带 inset 偏移）；滚动时叠上循环层，静态文本透明。
struct ScrollingText: View {
    let text: String
    var font: Font = .body
    var weight: Font.Weight?
    var foreground: Color = .primary
    /// 首字符相对容器左缘的偏移，默认 0（贴左缘）。播放条标题可传一个字符宽。
    var inset: CGFloat = 0

    static let defaultSpeed: CGFloat = 35
    static let pauseDuration: Double = 4
    static let fadeWidth: CGFloat = 16

    var gapCharacters: Int = 10
    var sync: ScrollingTextSync?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var containerWidth: CGFloat = 0
    @State private var textWidth: CGFloat = 0
    @State private var gapWidth: CGFloat = 0
    @State private var identity = UUID()
    /// 锁定的滚动里程。一旦确定就不再随布局抖动变化，保证停止点在 0。
    @State private var lockedDistance: CGFloat = 0

    private var gapText: String { String(repeating: "\u{00A0}", count: gapCharacters) }
    private var cycleDistance: CGFloat { textWidth + gapWidth }
    private var needsScroll: Bool {
        textWidth > containerWidth + 0.5 && containerWidth > 0 && lockedDistance > 0 && !reduceMotion
    }

    var body: some View {
        // 永不切换分支：静态文本始终占据空间，滚动层在测量完成后自然覆盖上去。
        Text(text)
            .font(font).fontWeight(weight).foregroundStyle(foreground).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .offset(x: inset)
            .opacity(needsScroll ? 0 : 1)
            .background(containerMeasure)
            .background(measureText)
            // 用透明度而不是条件分支隐藏滚动层，避免切换分支时重建视图树。
            .overlay(alignment: .leading) { maskedScroller.opacity(needsScroll ? 1 : 0) }
            .onPreferenceChange(ContainerWidthKey.self) { containerWidth = $0 }
            .onPreferenceChange(TextWidthKey.self) { textWidth = $0 }
            .onPreferenceChange(GapWidthKey.self) { gapWidth = $0 }
            .onAppear { tryLockDistance() }
            .onChange(of: text) { _, _ in lockedDistance = 0; tryLockDistance() }
            .onChange(of: textWidth) { _, _ in tryLockDistance() }
            .onChange(of: gapWidth) { _, _ in tryLockDistance() }
            .onChange(of: containerWidth) { _, _ in tryLockDistance() }
            .onDisappear { sync?.unregister(id: identity) }
            .accessibilityLabel(text)
    }

    private func tryLockDistance() {
        let candidate = textWidth + gapWidth
        guard candidate > 0, containerWidth > 0 else { return }
        let willScroll = textWidth > containerWidth + 0.5
        lockedDistance = willScroll ? candidate : 0
        sync?.register(id: identity, distance: willScroll ? candidate : 0)
    }

    // MARK: - 滚动层

    private var maskedScroller: some View {
        let layerWidth = max(containerWidth, 1) + Self.fadeWidth
        return TimelineView(.animation(minimumInterval: 1 / 60)) { context in
            HStack(spacing: 0) {
                scrollingText(text)
                scrollingText(gapText)
                scrollingText(text)
            }
            .fixedSize()
            .offset(x: Self.fadeWidth + inset + currentOffset(at: context.date))
            .frame(width: layerWidth, height: nil, alignment: .leading)
            .mask(alignment: .leading) { fadeMask(width: layerWidth) }
        }
        .offset(x: -Self.fadeWidth)
        .allowsHitTesting(false)
    }

    private func fadeMask(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(0), .black],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: Self.fadeWidth)
            Color.black
            LinearGradient(colors: [.black, .black.opacity(0)],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: Self.fadeWidth)
        }
        .frame(width: width, alignment: .leading)
    }

    private func currentOffset(at date: Date) -> CGFloat {
        guard lockedDistance > 0 else { return 0 }
        if let sync { return sync.phase(at: date, ownDistance: lockedDistance).offset }
        let travel = lockedDistance / Self.defaultSpeed
        let elapsed = max(0, date.timeIntervalSince(Self.localAnchor))
        let phase = elapsed.truncatingRemainder(dividingBy: travel + Self.pauseDuration)
        return phase < travel ? -lockedDistance * CGFloat(phase / travel) : -lockedDistance
    }

    private static let localAnchor = Date()

    private func scrollingText(_ value: String) -> some View {
        Text(value).font(font).fontWeight(weight).foregroundStyle(foreground).lineLimit(1).fixedSize()
    }

    // MARK: - 测量

    private var containerMeasure: some View {
        GeometryReader { proxy in
            Color.clear.preference(key: ContainerWidthKey.self, value: proxy.size.width)
        }
    }

    private var measureText: some View {
        ZStack {
            scrollingText(text).background(GeometryReader { proxy in
                Color.clear.preference(key: TextWidthKey.self, value: proxy.size.width)
            })
            scrollingText(gapText).background(GeometryReader { proxy in
                Color.clear.preference(key: GapWidthKey.self, value: proxy.size.width)
            })
        }
        .hidden()
        .allowsHitTesting(false)
    }
}

private struct ContainerWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct TextWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct GapWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}