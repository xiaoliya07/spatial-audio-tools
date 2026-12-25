import Foundation

@main
struct PlaybackSliderValuesCheck {
    static func main() {
        let cases: [(Double, Double, Double, Double)] = [
            (0, 100, 60, 0), (50, 100, 60, 30), (100, 100, 60, 60),
            (-5, 100, 60, 0), (105, 100, 60, 60), (1, 0, 60, 0),
            (1, 100, .infinity, 0), (.nan, 100, 60, 0)
        ]
        for (x, width, duration, expected) in cases {
            let actual = PlaybackSliderValues.seekPosition(x: x, width: width, duration: duration)
            precondition(actual == expected, "seekPosition(\(x), \(width), \(duration)) = \(actual), expected \(expected)")
        }
        precondition(PlaybackSliderValues.snappedVolume(-1) == 0)
        precondition(PlaybackSliderValues.snappedVolume(0.05) == 0)
        precondition(PlaybackSliderValues.snappedVolume(1.04) == 1)
        precondition(PlaybackSliderValues.snappedVolume(2.05) == 2)
        precondition(PlaybackSliderValues.snappedVolume(4) == 2)
        precondition(PlaybackSliderValues.snappedVolume(.nan) == 1)
        precondition(PlaybackSliderValues.snappedVolume(0.94) == 1)
        precondition(PlaybackSliderValues.snappedVolume(1.06) == 1)
        precondition(PlaybackSliderValues.snappedVolume(1.94) == 2)
        precondition(PlaybackSliderValues.snappedVolume(1.061) == 1.061)
        print("PlaybackSliderValues checks passed")
    }
}
