import Foundation
import SceneKit
import simd

/// SceneKit advances the orbit on its render thread. The main thread only
/// samples it for angle labels and object annotations, never drives its frames.
final class MonitorCameraTransition: @unchecked Sendable {
    struct Sample {
        let orbit: SpeakerMonitorViewpoint.Orbit
        let finished: Bool
    }

    private let lock = NSLock()
    private var current: Sample
    private let start: SpeakerMonitorViewpoint.Orbit
    private let target: SpeakerMonitorViewpoint.Orbit
    private let duration: TimeInterval
    private let distance: Double
    private let height: Double
    private let tracksLogicCalibration: Bool

    init(start: SpeakerMonitorViewpoint.Orbit, request: SpeakerMonitorViewpoint.Transition,
         distance: Double, height: Double, tracksLogicCalibration: Bool = false) {
        self.tracksLogicCalibration = tracksLogicCalibration
        self.start = start
        target = request.target
        duration = request.duration
        self.distance = distance
        self.height = height
        current = Sample(orbit: start, finished: false)
    }

    var sample: Sample { lock.withLock { current } }

    func action() -> SCNAction {
        SCNAction.customAction(duration: duration) { [self] node, elapsed in
            let progress = min(1, Double(elapsed) / max(0.001, duration))
            let orbit = SpeakerMonitorViewpoint.interpolate(from: start, to: target, progress: progress)
            Self.placeCamera(node, orbit: orbit,
                distance: tracksLogicCalibration ? SpeakerMonitorViewpoint.logicDistance(pitch: orbit.pitch) : distance,
                height: tracksLogicCalibration ? SpeakerMonitorViewpoint.logicTargetHeight(pitch: orbit.pitch) : height)
            lock.withLock { current = Sample(orbit: orbit, finished: progress >= 1) }
        }
    }

    static func placeCamera(_ node: SCNNode, orbit: SpeakerMonitorViewpoint.Orbit,
                            distance: Double, height: Double) {
        let yaw = SpeakerMonitorViewpoint.cameraYaw(for: orbit.yaw)
        node.position = SCNVector3(distance * sin(yaw) * cos(orbit.pitch),
                                  height + distance * sin(orbit.pitch),
                                  distance * cos(yaw) * cos(orbit.pitch))
        // Derive orientation from the same yaw/pitch orbit as the position.
        // Switching the look-at up vector near overhead caused a visible snap.
        node.simdOrientation = simd_quatf(angle: Float(yaw), axis: SIMD3(0, 1, 0)) *
            simd_quatf(angle: Float(-orbit.pitch), axis: SIMD3(1, 0, 0))
    }
}
