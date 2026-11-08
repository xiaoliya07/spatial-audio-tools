import AppKit
import SceneKit

@main
struct SpeakerRoomLayoutSmoke {
    @MainActor
    static func main() {
        _ = NSApplication.shared

        precondition(SpeakerRoomLayout.dolbyGuidePresets.count == 36, "All 36 unique Dolby guide placements must be available")
        let expectedVariants = ["2.1": 1, "2.1.2": 1, "3.1": 1, "3.1.2": 1,
            "4.1": 1, "4.1.2": 2, "4.1.4": 1, "5.1": 1, "5.1.2": 2, "5.1.4": 4,
            "7.1": 1, "7.1.2": 2, "7.1.4": 5, "7.1.6": 4,
            "9.1": 1, "9.1.2": 2, "9.1.4": 2, "9.1.6": 3, "11.1.8": 1]
        let actualVariants = Dictionary(grouping: SpeakerRoomLayout.dolbyGuidePresets, by: \.configuration).mapValues(\.count)
        precondition(actualVariants == expectedVariants, "Dolby configuration and placement inventory must remain complete")
        precondition(SpeakerRoomLayout.dolbyGuidePresets.allSatisfy { $0.sourcePath != nil })
        precondition(SpeakerRoomLayout.allPresets.contains { $0.id == "11.1" })
        for configuration in ["4.1.2", "5.1.2", "5.1.4", "7.1.4", "7.1.6", "9.1.6"] {
            let variants = SpeakerRoomLayout.allPresets.filter { $0.configuration == configuration }
            precondition(variants.count >= 2)
            precondition(variants.dropFirst().allSatisfy { $0.speakers != variants[0].speakers }, "Placement variants must differ")
        }
        precondition(Set(SpeakerRoomLayout.allPresets.map(\.id)).count == SpeakerRoomLayout.allPresets.count,
                     "Preset identifiers must be unique")

        let host = SpeakerLayoutRoomSceneHost(frame: NSRect(x: 0, y: 0, width: 960, height: 540))
        precondition(!host.allowsCameraControl, "Room camera must stay fixed")
        precondition(host.pointOfView?.camera?.fieldOfView == 30, "Room field of view must stay fixed")
        let window = NSWindow(contentRect: NSRect(x: -1800, y: -1000, width: 960, height: 540),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let initialCamera = host.pointOfView!.transform

        for preset in SpeakerRoomLayout.allPresets {
            let expectedCount = preset.ground + preset.lfe + preset.top
            precondition(preset.speakers.count == expectedCount,
                         "\(preset.id) has \(preset.speakers.count) speakers; expected \(expectedCount)")
            precondition(Set(preset.speakers.map(\.name)).count == expectedCount,
                         "\(preset.id) contains duplicate speaker names")
            precondition(preset.speakers.allSatisfy {
                abs($0.position.x) <= 1 && abs($0.position.y) <= 1 && (0...1).contains($0.position.z)
            }, "\(preset.id) contains a speaker outside normalized room bounds")

            host.update(layout: preset, highlightedSpeaker: nil)
            precondition(SCNMatrix4EqualToMatrix4(initialCamera, host.pointOfView!.transform),
                         "Changing layouts must not move the Room camera")
            let knownNames = Set(SpeakerRoomLayout.allPresets.flatMap { $0.speakers.map(\.name) })
            let visibleNames = knownNames.filter {
                host.scene!.rootNode.childNode(withName: $0, recursively: true) != nil
            }
            precondition(visibleNames.count == expectedCount,
                         "\(preset.id) left stale or missing speakers in the 3D scene")
            for speaker in preset.speakers {
                let root = host.scene!.rootNode.childNode(withName: speaker.name, recursively: true)!
                for node in root.childNodes where node.name == "speaker.cabinet" || node.name == "speaker.standBase" {
                    let box = node.boundingBox
                    for x in [box.min.x, box.max.x] {
                        for y in [box.min.y, box.max.y] {
                            for z in [box.min.z, box.max.z] {
                                let point = host.projectPoint(node.convertPosition(SCNVector3(x, y, z), to: nil))
                                precondition((0...960).contains(point.x) && (0...540).contains(point.y),
                                             "\(preset.id) clips \(speaker.name) outside the fixed frame")
                            }
                        }
                    }
                }
            }
        }

        let referencePreset = SpeakerRoomLayout.preset(id:
            ProcessInfo.processInfo.environment["SPEAKER_ROOM_SNAPSHOT_LAYOUT"] ?? "5.1.2")
        host.update(layout: referencePreset, highlightedSpeaker: nil)
        host.layoutSubtreeIfNeeded()
        SCNTransaction.flush()

        for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: 420, y: 260),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            switch type {
            case .leftMouseDown: host.mouseDown(with: event)
            case .leftMouseDragged: host.mouseDragged(with: event)
            default: host.mouseUp(with: event)
            }
        }
        let scroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                             wheelCount: 1, wheel1: 120, wheel2: 0, wheel3: 0)!
        host.scrollWheel(with: NSEvent(cgEvent: scroll)!)
        precondition(SCNMatrix4EqualToMatrix4(initialCamera, host.pointOfView!.transform),
                     "Dragging and scrolling must not change the Room camera")
        precondition(host.pointOfView?.camera?.fieldOfView == 30,
                     "Scrolling must not zoom the Room camera")
        if let path = ProcessInfo.processInfo.environment["SPEAKER_ROOM_SNAPSHOT_PATH"] {
            let snapshot = host.snapshot()
            if let tiff = snapshot.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try! png.write(to: URL(fileURLWithPath: path))
            }
        }

        let immersive = SpeakerRoomLayout.preset(id: "11.1.8")
        host.update(layout: immersive, highlightedSpeaker: nil)
        precondition(immersive.speakers.filter { $0.group.isOverhead }.count == 8)
        precondition(immersive.speakers.filter { $0.group == .sideRear }.count == 2)
        window.close()
        print("PASS \(SpeakerRoomLayout.allPresets.count) layouts, Dolby guide list, speaker counts, unique names, visible cabinets and stands, fixed camera after layout changes, drag and scroll, 11.1.8 overhead and wall speakers")
    }
}
