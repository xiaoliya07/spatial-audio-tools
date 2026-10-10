import Foundation

/// The monitor uses SceneKit -Z as the room's front direction.
enum SpeakerMonitorViewpoint {
    static let angleYaw = -55.0 * .pi / 180
    static let anglePitch = 20.0 * .pi / 180
    // Camera yaw 0 looks from +Z toward the room. The room front is -Z,
    // therefore the front preset is π and the rear preset is 0.
    static let frontYaw = Double.pi
    static let rearYaw = 0.0
    static let leftYaw = -Double.pi / 2
    static let rightYaw = Double.pi / 2
    // Keep forward at the top of the overhead view, matching the floor arrow.
    static let overheadYaw = 0.0
    // Stop just before the pole so the camera retains a stable up direction.
    static let maximumPitch = Double.pi / 2 - 0.001

    static func boundedPitch(_ value: Double) -> Double {
        min(maximumPitch, max(0, value))
    }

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
        let startPitch = boundedPitch(start.pitch)
        let targetPitch = boundedPitch(target.pitch)
        return Orbit(yaw: start.yaw + yawDelta * eased,
                     pitch: startPitch + (targetPitch - startPitch) * eased,
                     zoom: start.zoom + (target.zoom - start.zoom) * eased)
    }

    static func degrees(for horizontalAngle: Double) -> Int {
        let degrees = (horizontalAngle * 180 / .pi).truncatingRemainder(dividingBy: 360)
        return Int((degrees < 0 ? degrees + 360 : degrees).rounded()) % 360
    }
}
