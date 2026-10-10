import AppKit
import SceneKit

// Compile with SpeakerMonitorLayout, SpeakerMonitorViewpoint, SpeakerRoomGeometry and SpeakerRoomSceneView.
// The acceptance table is the user's monitor coordinates, not SceneKit/grid coordinates.
@main
struct VerifySpeakerMonitor {
    @MainActor static func main() {
        _ = NSApplication.shared
        let expected: [String: SIMD3<Double>] = [
            "L": [-100, 100, 0], "R": [100, 100, 0], "C": [0, 100, 0],
            "Ls": [-100, 0, 0], "Rs": [100, 0, 0],
            "Lrs": [-100, -100, 0], "Rrs": [100, -100, 0],
            "Lw": [-100, 68, 0], "Rw": [100, 68, 0],
            "Ltf": [-100, 100, 100], "Rtf": [100, 100, 100],
            "Ltm": [100, 0, 100], "Rtm": [-100, 0, 100],
            "Ltr": [-100, -100, 100], "Rtr": [100, -100, 100]
        ]
        let view = SpeakerRoomSceneCanvas(frame: NSRect(x: 0, y: 0, width: 480, height: 400))
        let root = view.scene!.rootNode
        let full = SpeakerMonitorLayout()
        precondition(Set(full.configuredSpeakers.map(\.name)) == Set(expected.keys))
        for speaker in full.configuredSpeakers {
            precondition(speaker.position == expected[speaker.name]!, "Incorrect source coordinates: \(speaker.name)")
            let node = root.childNode(withName: speaker.name, recursively: false)!
            let p = node.position
            // Read back the actual node in display units: horizontal extents are ±100,
            // and the ceiling is 100. This catches double conversion and axis swaps.
            let actual = SIMD3(Double(p.x) * 50, Double(p.z) * 50, Double(p.y) * 40)
            let target = expected[speaker.name]!
            for axis in 0..<3 {
                precondition(abs(actual[axis] - target[axis]) < 0.0001,
                             "Incorrect scene coordinates: \(speaker.name), \(actual)")
            }
        }
        precondition(root.childNode(withName: "LFE", recursively: true) == nil)

        view.updateSpeakers(full)
        view.yaw = 125 * .pi / 180
        view.pitch = 20 * .pi / 180
        view.updateCamera()
        precondition(SpeakerMonitorViewpoint.degrees(for: view.yaw) == 125)
        precondition(view.pointOfView!.position.x < 0 && view.pointOfView!.position.z > 0,
                     "125° must observe the room from the front-left")
        let pairs = [("L", "R"), ("Ls", "Rs"), ("Lrs", "Rrs"),
                     ("Lw", "Rw"), ("Ltf", "Rtf"), ("Ltr", "Rtr")]
        for (left, right) in pairs {
            let l = view.projectPoint(root.childNode(withName: left, recursively: false)!.position)
            let r = view.projectPoint(root.childNode(withName: right, recursively: false)!.position)
            precondition(l.x < r.x, "Reversed screen positions at 125°/20°: \(left), \(right)")
        }
        // The user explicitly places Ltm at +100 and Rtm at -100.
        let ltm = view.projectPoint(root.childNode(withName: "Ltm", recursively: false)!.position)
        let rtm = view.projectPoint(root.childNode(withName: "Rtm", recursively: false)!.position)
        precondition(rtm.x < ltm.x, "Keep the user's Ltm/Rtm coordinate table")
        for (yaw, axis, sign) in [(SpeakerMonitorViewpoint.frontYaw, 2, 1.0),
                                 (SpeakerMonitorViewpoint.rearYaw, 2, -1.0),
                                 (SpeakerMonitorViewpoint.leftYaw, 0, -1.0),
                                 (SpeakerMonitorViewpoint.rightYaw, 0, 1.0)] {
            view.yaw = yaw
            view.pitch = 0
            view.updateCamera()
            precondition(Double(view.pointOfView!.simdPosition[axis]) * sign > 0)
        }

        var combinations = 0
        for ground in [1, 2, 3, 5, 7, 9] {
            for lfe in [0, 1] {
                for top in [0, 2, 4, 6] {
                    var layout = SpeakerMonitorLayout(groundCount: ground, lfeCount: lfe, topCount: top)
                    view.updateSpeakers(layout)
                    let shown = root.childNodes.filter { expected[$0.name ?? ""] != nil && !$0.isHidden }
                    precondition(shown.count == ground + top, "Wrong visible count for \(ground).\(lfe).\(top)")
                    for group in SpeakerMonitorLayout.Group.groundGroups {
                        layout.hiddenGroups.insert(group)
                        view.updateSpeakers(layout)
                        for speaker in layout.configuredSpeakers where speaker.group == group {
                            precondition(root.childNode(withName: speaker.name, recursively: false)!.isHidden)
                        }
                    }
                    precondition(root.childNodes.filter { expected[$0.name ?? ""] != nil && !$0.isHidden }.count == top)
                    combinations += 1
                }
            }
        }
        print("PASS: 15 coordinates, LFE absent, 125°/20° screen positions, camera presets, \(combinations) layouts and visibility")
    }
}
