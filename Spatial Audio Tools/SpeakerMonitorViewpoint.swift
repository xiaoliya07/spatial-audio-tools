import Foundation

/// The monitor uses SceneKit -Z as the room's front direction.
enum SpeakerMonitorViewpoint {
    static let angleYaw = -54.50446670363903 * .pi / 180
    static let anglePitch = 20.39847402900042 * .pi / 180
    static let rendererRoomYaw = -45.0 * .pi / 180
    static let rendererRoomPitch = 15.0 * .pi / 180
    // Camera yaw 0 looks from +Z toward the room. The room front is -Z,
    // therefore the front preset is π and the rear preset is 0.
    static let frontYaw = Double.pi
    static let rearYaw = 0.0
    static let leftYaw = -Double.pi / 2
    static let rightYaw = Double.pi / 2
    // Keep forward at the top of the overhead view, matching the floor arrow.
    static let overheadYaw = 0.0
    static let minimumPitch = -20.0 * .pi / 180
    static let maximumPitch = Double.pi / 2

    static func boundedPitch(_ value: Double) -> Double {
        min(maximumPitch, max(minimumPitch, value))
    }

    struct Orbit: Sendable {
        var yaw: Double
        var pitch: Double
        var zoom: Double
    }

    struct Transition {
        let id = UUID()
        let target: Orbit
        let duration: TimeInterval
    }

    static func cameraYaw(for horizontalAngle: Double) -> Double {
        horizontalAngle
    }

    static func anglePreset(for style: ObjectMonitorStyle) -> Orbit {
        style.usesRendererRoom
            ? Orbit(yaw: rendererRoomYaw, pitch: rendererRoomPitch, zoom: 1)
            : Orbit(yaw: angleYaw, pitch: anglePitch, zoom: 1)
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
