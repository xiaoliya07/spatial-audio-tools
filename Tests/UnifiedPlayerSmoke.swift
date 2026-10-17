import AppKit
import SwiftUI

@main struct UnifiedPlayerSmoke {
    @MainActor static func contains<T: NSView>(_ type: T.Type, in view: NSView) -> Bool {
        view is T || view.subviews.contains { contains(type, in: $0) }
    }

    @MainActor static func run() async throws {
        precondition(WorkspacePage.allCases.map(\.title) == [
            "主页", "空间音频播放器", "Dolby Atmos 解码", "360RA 解码", "Audio Vivid 解码", "ADM BWF 渲染"
        ])
        let navigation = WorkspaceNavigation()
        precondition(navigation.page == .home && navigation.inspector == .playlist,
                     "Launch must show Home with the playlist available for importing")
        for page in WorkspacePage.allCases {
            navigation.page = page
            navigation.layoutGuidePresented = page == .spatialPlayback
            navigation.inspector = .lyrics
            for _ in 0..<3 {
                navigation.toggleFullscreenMonitor()
                precondition(navigation.objectMonitorFullscreen && navigation.page == page)
                navigation.toggleFullscreenMonitor()
                precondition(!navigation.objectMonitorFullscreen && navigation.page == page &&
                             navigation.layoutGuidePresented == (page == .spatialPlayback) && navigation.inspector == .lyrics,
                             "Opening and closing the monitor must preserve the page, guide and inspector")
            }
        }
        print("PASS Home on launch and monitor round trips preserve every selected page")
        let player = PlaybackModel()
        player.volume = 0
        let dolbyOrbit = SpeakerMonitorOrbitState(), raOrbit = RAMonitorOrbitState()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 850),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer {
            player.stop(); player.cancelDecodedSessions(); player.cancelObjectSessions()
            window.close()
        }
        let suite = URL(fileURLWithPath: CommandLine.arguments[1])
        let raw = suite.appendingPathComponent("inp/sine_1khz_cicp6.mhas")
        let mp4 = suite.appendingPathComponent("inp/sine_1khz_cicp6.mp4")
        let eac3 = Bundle.main.url(forResource: "PlaybackWarmup", withExtension: "ec3")!
        let vivid = URL(fileURLWithPath: CommandLine.arguments[2])
        let adm = try makeADM()
        defer { try? FileManager.default.removeItem(at: adm) }
        var importCount = 0
        let imports = player.filesImported.sink {
            importCount += 1
            navigation.presentImportedAudio()
        }
        defer { imports.cancel() }
        navigation.page = .atmosRendering
        navigation.layoutGuidePresented = true
        navigation.inspector = nil
        navigation.objectMonitorFullscreen = true
        player.addFiles([adm])
        try await finishImport(player)
        precondition(importCount == 1 && player.file == adm && navigation.page == .spatialPlayback &&
                     navigation.inspector == .lyrics && !navigation.layoutGuidePresented && !navigation.objectMonitorFullscreen,
                     "A successful import must select the player, reveal lyrics and dismiss overlays")
        player.stop()
        navigation.page = .decode360RA
        navigation.inspector = .playlist
        player.select(adm, autoplay: false)
        player.addFiles([adm])
        try await finishImport(player)
        player.addFiles([adm.deletingLastPathComponent().appendingPathComponent("missing-\(UUID()).m4a")])
        try await finishImport(player)
        precondition(importCount == 1 && navigation.page == .decode360RA && navigation.inspector == .playlist,
                     "Track selection, duplicate imports and invalid imports must preserve navigation")
        player.clearPlaylist()
        player.addFiles([adm])
        player.clearPlaylist()
        try await finishImport(player)
        precondition(importCount == 1 && player.files.isEmpty && navigation.page == .decode360RA,
                     "Cancelling an import by clearing the playlist must not navigate")
        print("PASS successful imports reveal player and lyrics; selection, duplicates, invalid and cancelled imports keep the page")
        for fullscreen in [false, true] {
            if fullscreen {
                window.contentView = NSHostingView(rootView: FullWindowPlaybackMonitorView(player: player,
                    active: true, dolbyOrbit: dolbyOrbit, raOrbit: raOrbit, exit: {}))
            } else {
                window.contentView = NSHostingView(rootView: PlaybackView(player: player,
                    dolbyOrbit: dolbyOrbit, raOrbit: raOrbit, objectMonitorFullscreen: .constant(false)))
            }
            let hosting = window.contentView!
            // Both directions, including MP4's asynchronous content probe.
            // No engine is launched merely to test visual selection.
            for (url, mpegH, isADM, isVivid) in [(raw, true, false, false), (vivid, false, false, true),
                                      (eac3, false, false, false), (mp4, true, false, false),
                                      (adm, false, true, false), (vivid, false, false, true), (raw, true, false, false)] {
                player.select(url, autoplay: false)
                let deadline = Date().addingTimeInterval(5)
                while player.isClassifyingInput && Date() < deadline {
                    try await Task.sleep(for: .milliseconds(20))
                }
                let speakerMonitor = mpegH || isVivid
                while Date() < deadline {
                    hosting.layoutSubtreeIfNeeded()
                    if contains(RASphericalMonitorHost.self, in: hosting) == speakerMonitor &&
                        contains(SpeakerRoomSceneHost.self, in: hosting) != speakerMonitor { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                precondition(!player.isClassifyingInput && player.isMPEGH == mpegH && player.isADMBWF == isADM && player.isAudioVivid == isVivid)
                precondition(contains(RASphericalMonitorHost.self, in: hosting) == speakerMonitor,
                             "\(url.lastPathComponent) fullscreen=\(fullscreen): speaker input must select WalkMix")
                precondition(contains(SpeakerRoomSceneHost.self, in: hosting) != speakerMonitor,
                             "E-AC-3 / ADM must select the object monitor")
                precondition(window.contentView === hosting,
                             "Changing format must update the unified player without replacing its page")
            }
            print("PASS \(fullscreen ? "full-window" : "normal") player automatically routes raw MPEG-H, MP4, Audio Vivid, E-AC-3 and ADM BWF")
        }
    }

    @MainActor static func finishImport(_ player: PlaybackModel) async throws {
        let deadline = Date().addingTimeInterval(10)
        while player.isImporting && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(!player.isImporting, "Import did not finish")
    }

    static func makeADM() throws -> URL {
        func word<T: FixedWidthInteger>(_ value: T) -> Data {
            var value = value.littleEndian
            return withUnsafeBytes(of: &value) { Data($0) }
        }
        func chunk(_ id: String, _ data: Data) -> Data {
            Data(id.utf8) + word(UInt32(data.count)) + data + (data.count & 1 == 0 ? Data() : Data([0]))
        }
        let xml = Data("""
        <audioFormatExtended><audioChannelFormat audioChannelFormatID="AC_00031001" typeDefinition="Objects" audioChannelFormatName="Object 1">
        <audioBlockFormat rtime="00:00:00.00000" duration="00:00:01.00000"><cartesian>1</cartesian><position coordinate="X">0</position><position coordinate="Y">0</position><position coordinate="Z">0</position></audioBlockFormat>
        </audioChannelFormat></audioFormatExtended>
        """.utf8)
        let format = word(UInt16(3)) + word(UInt16(1)) + word(UInt32(48000)) +
            word(UInt32(192000)) + word(UInt16(4)) + word(UInt16(32))
        let body = chunk("fmt ", format) + chunk("data", Data(count: 48000 * 4)) + chunk("axml", xml)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("UnifiedPlayer-\(UUID()).wav")
        try (Data("RIFF".utf8) + word(UInt32(body.count + 4)) + Data("WAVE".utf8) + body).write(to: url)
        return url
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL unified player: \(error)"); exit(1) }
        }
        NSApplication.shared.run()
    }
}
