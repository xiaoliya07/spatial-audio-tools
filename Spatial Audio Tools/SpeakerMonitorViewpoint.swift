import Foundation

/// Monitor azimuth: rear 0°, left 90°, front 180°, right 270°.
/// SceneKit's orbit begins at the front, so the conversion happens only at the camera.
enum SpeakerMonitorViewpoint {
    static let angleYaw = 125.0 * .pi / 180
    static let anglePitch = 20.0 * .pi / 180
    static let frontYaw = Double.pi
    static let rearYaw = 0.0
    static let leftYaw = Double.pi / 2
    static let rightYaw = 3 * Double.pi / 2

    static func cameraYaw(for horizontalAngle: Double) -> Double {
        horizontalAngle - .pi
    }

    static func degrees(for horizontalAngle: Double) -> Int {
        let degrees = (horizontalAngle * 180 / .pi).truncatingRemainder(dividingBy: 360)
        return Int((degrees < 0 ? degrees + 360 : degrees).rounded()) % 360
    }
}
