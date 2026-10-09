import Foundation

enum PlaybackSliderValues {
    static let volumeDetents: [Double] = [0, 1, 2, 4]

    static func snappedVolume(_ proposed: Double) -> Double {
        guard proposed.isFinite else { return 1 }
        let bounded = min(4, max(0, proposed))
        if let detent = volumeDetents.first(where: { abs($0 - bounded) <= 0.06 }) { return detent }
        return bounded
    }
}
