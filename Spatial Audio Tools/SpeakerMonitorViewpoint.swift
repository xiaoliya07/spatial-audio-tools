import Foundation

/// Monitor azimuth: front 0°, right 90°, rear 180°, left 270°.
enum SpeakerMonitorViewpoint {
    static let angleYaw = -55.0 * .pi / 180
    static let anglePitch = 20.0 * .pi / 180
    static let frontYaw = 0.0
    static let rearYaw = Double.pi
    static let leftYaw = -Double.pi / 2
    static let rightYaw = Double.pi / 2

    struct Orbit {
        var yaw: Double
        var pitch: Double
        var zoom: Double
    }

    static func cameraYaw(for horizontalAngle: Double) -> Double {
        horizontalAngle
    }

    /// Interpolate orbit angles, not camera positions, to stay on the drag orbit.
    static func interpolate(from start: Orbit, to target: Orbit, progress: Double) -> Orbit {
        let t = min(1, max(0, progress))
        let eased = t * t * (3 - 2 * t)
        let yawDelta = atan2(sin(target.yaw - start.yaw), cos(target.yaw - start.yaw))
        return Orbit(yaw: start.yaw + yawDelta * eased,
                     pitch: start.pitch + (target.pitch - start.pitch) * eased,
                     zoom: start.zoom + (target.zoom - start.zoom) * eased)
    }

    static func degrees(for horizontalAngle: Double) -> Int {
        let degrees = (horizontalAngle * 180 / .pi).truncatingRemainder(dividingBy: 360)
        return Int((degrees < 0 ? degrees + 360 : degrees).rounded()) % 360
    }
}
