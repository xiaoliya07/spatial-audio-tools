import Foundation

enum PlaybackSliderValues {
    static let volumeDetents: [Double] = [0, 1, 5, 10]

    static func snappedVolume(_ proposed: Double) -> Double {
        guard proposed.isFinite else { return 1 }
        let bounded = min(10, max(0, proposed))
        let threshold = 0.06
        if let detent = volumeDetents.first(where: { abs($0 - bounded) <= threshold }) { return detent }
        return bounded
    }
}
