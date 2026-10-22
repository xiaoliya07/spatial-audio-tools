import Foundation

enum PlaybackSliderValues {
    static let volumeDetents: [Double] = [0, 1, 2]
    static let maximumVolume = 2.0
    static let defaultVolume = 1.0

    static func seekPosition(x: Double, width: Double, duration: Double) -> Double {
        guard x.isFinite, width.isFinite, duration.isFinite, width > 0, duration > 0 else { return 0 }
        return min(1, max(0, x / width)) * duration
    }

    static func snappedVolume(_ proposed: Double) -> Double {
        guard proposed.isFinite else { return 1 }
        let bounded = min(maximumVolume, max(0, proposed))
        let threshold = 0.06
        if let detent = volumeDetents.first(where: { abs($0 - bounded) <= threshold }) { return detent }
        return bounded
    }
}
