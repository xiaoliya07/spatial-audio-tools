import AppKit
import AVFoundation
import SwiftUI

@main struct UnifiedPlayerSmoke {
    @MainActor static func contains<T: NSView>(_ type: T.Type, in view: NSView) -> Bool {
        view is T || view.subviews.contains { contains(type, in: $0) }
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String = "Assertion failed", line: UInt = #line) {
        if !condition() { fatalError("Line \(line): \(message)") }
    }

    @MainActor static func run() async throws {
        for format in ["AC-4 IMS", "AC-4 L3", "AC-4 L4", "E-AC-3 JOC"] {
            require(PlaybackFormatLogo.resolve(format)?.asset == "SidebarAtmos",
                    "\(format) must show the Dolby logo in playback controls")
        }
        let styleKey = "raSpatialMonitorStyle"
        let savedStyle = UserDefaults.standard.object(forKey: styleKey)
        UserDefaults.standard.set(RASpatialMonitorStyle.walkMix.rawValue, forKey: styleKey)
        defer { UserDefaults.standard.set(savedStyle, forKey: styleKey) }
        require(WorkspacePage.allCases.map(\.title) == [
            "主页", "空间音频播放器", "Dolby Atmos 解码", "360RA 解码", "Audio Vivid 解码", "ADM BWF 渲染"
        ])
        let navigation = WorkspaceNavigation()
        require(navigation.page == .home && navigation.inspector == .playlist,
                     "Launch must show Home with the playlist available for importing")
        for page in WorkspacePage.allCases {
            navigation.page = page
            navigation.layoutGuidePresented = page == .spatialPlayback
            navigation.inspector = .lyrics
            navigation.presentFullscreenPlayback()
            require(navigation.objectMonitorFullscreen &&
                         navigation.page == page && navigation.inspector == .lyrics,
                         "The cover must open listening mode over the original page and inspector")
            navigation.objectMonitorFullscreen = false
            require(navigation.page == page && navigation.inspector == .lyrics &&
                         navigation.layoutGuidePresented == (page == .spatialPlayback),
                         "Closing full-window playback must preserve workspace state")
        }

        print("PASS Home on launch and monitor round trips preserve every selected page")
        verifyImmersiveLyrics()
        verifyVolumeControl()
        try await verifyAnimatedArtwork()
        let player = PlaybackModel()
        require(player.layout.name == "9.1.6" && player.decoder == .dolbyReferencePlayer &&
                     player.objectRenderer == .dolby && player.mpegHLayout == .standard22Point2,
                     "Default playback must use Dolby / Reference Player / 9.1.6 and 360RA 22.2")
        let jocPlayer = PlaybackModel()
        let jocFile = FileManager.default.temporaryDirectory.appendingPathComponent("joc-default.eac3")
        jocPlayer.metadata[jocFile] = PlaybackTrackMetadata(title: "JOC", artist: "", album: "", duration: 1,
                                                            artworkData: nil, audioFormat: "E-AC-3 JOC")
        jocPlayer.files = [jocFile]
        jocPlayer.select(jocFile, autoplay: false)
        require(jocPlayer.layout.name == "9.1.6", "E-AC-3 JOC must retain the default spatial layout")
        jocPlayer.clearPlaylist()
        require(ConversionModel().layout.name == "9.1.6" &&
                     ConversionModel().engine == .dolbyReferencePlayer &&
                     RADecoderModel().speakerLayout == .standard22Point2,
                     "Export defaults must match the format defaults")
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
        }
        defer { imports.cancel() }
        navigation.page = .atmosRendering
        navigation.layoutGuidePresented = true
        navigation.inspector = nil
        navigation.objectMonitorFullscreen = true
        player.addFiles([adm])
        try await finishImport(player)
        require(player.metadata[adm]?.audioFormat == "ADM BWF" &&
                     player.metadata[adm]?.channelAudioInfo == nil,
                     "ADM metadata must retain its format rather than the PCM carrier")
        require(PlaybackFormatLogo.resolve(player.metadata[adm]?.audioFormat)?.asset == "SidebarAtmos" &&
                     PlaybackFormatLogo.resolve(player.inputFormat)?.asset == "SidebarAtmos",
                     "Imported ADM must use the Dolby logo in both the playlist and transport")
        let conventionalDolby = await PlaybackMetadataReader.read(eac3)
        require(conventionalDolby.audioFormat == "E-AC-3" && conventionalDolby.channelAudioInfo != nil &&
                     PlaybackFormatLogo.resolve(conventionalDolby.audioFormat)?.asset == "SidebarAtmos",
                     "Conventional E-AC-3 must show the Dolby logo while keeping channel playback")
        print("PASS imported ADM and conventional E-AC-3 retain their playback routes and Dolby logos")
        require(importCount == 1 && player.file == adm && navigation.page == .atmosRendering &&
                     navigation.inspector == nil && navigation.layoutGuidePresented && navigation.objectMonitorFullscreen,
                     "A successful import must preserve the selected page, inspector and overlays")
        player.stop()
        navigation.page = .decode360RA
        navigation.inspector = .playlist
        player.select(adm, autoplay: false)
        player.addFiles([adm])
        try await finishImport(player)
        player.addFiles([adm.deletingLastPathComponent().appendingPathComponent("missing-\(UUID()).m4a")])
        try await finishImport(player)
        require(importCount == 1 && navigation.page == .decode360RA && navigation.inspector == .playlist,
                     "Track selection, duplicate imports and invalid imports must preserve navigation")
        player.clearPlaylist()
        player.addFiles([adm])
        player.clearPlaylist()
        try await finishImport(player)
        require(importCount == 1 && player.files.isEmpty && navigation.page == .decode360RA,
                     "Cancelling an import by clearing the playlist must not navigate")
        print("PASS imports, selection, duplicates, invalid and cancelled imports preserve navigation")
        player.select(raw, autoplay: false)
        let classificationDeadline = Date().addingTimeInterval(10)
        while player.isClassifyingInput && Date() < classificationDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        require(!player.isClassifyingInput && player.isMPEGH,
                     "The monitor style check must wait for source classification")
        let raCamera = RAMonitorOrbitState()
        window.contentView = NSHostingView(rootView: RAPlaybackMonitorView(player: player, sharedOrbit: raCamera))
        try await Task.sleep(for: .milliseconds(150))
        require(raCamera.yaw == 0 && abs(raCamera.pitch * 180 / .pi - 6) < 0.001,
                     "WalkMix angle preset must start at direction zero and elevation six degrees")
        for style in RASpatialMonitorStyle.allCases {
            UserDefaults.standard.set(style.rawValue, forKey: styleKey)
            let styleDeadline = Date().addingTimeInterval(5)
            while Date() < styleDeadline {
                if contains(RASphericalMonitorHost.self, in: window.contentView!) == (style == .walkMix) &&
                    contains(SpeakerRoomSceneHost.self, in: window.contentView!) == (style != .walkMix) { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let native = window.contentView!
            require(contains(RASphericalMonitorHost.self, in: native) == (style == .walkMix) &&
                contains(SpeakerRoomSceneHost.self, in: native) == (style != .walkMix),
                "RA monitor style \(style.rawValue): MPEG-H=\(player.isMPEGH), sphere=\(contains(RASphericalMonitorHost.self, in: native)), room=\(contains(SpeakerRoomSceneHost.self, in: native))")
            window.contentView = NSHostingView(rootView: RAPlaybackMonitorView(player: player,
                active: true, sharedOrbit: raCamera, sceneOnly: true))
            try await Task.sleep(for: .milliseconds(150))
            require(contains(SpeakerRoomSceneHost.self, in: window.contentView!) == (style != .walkMix),
                         "Immersive RA monitor must retain the selected style")
        }
        UserDefaults.standard.set(RASpatialMonitorStyle.walkMix.rawValue, forKey: styleKey)
        try await Task.sleep(for: .milliseconds(100))
        print("PASS RA styles switch actual native scenes, persist into immersive mode and default WalkMix to 0/6 degrees")
        for fullscreen in [false, true] {
            if fullscreen {
                window.contentView = NSHostingView(rootView: FullWindowPlaybackView(player: player,
                    active: true, exit: {}, dolbyOrbit: dolbyOrbit, raOrbit: raOrbit))
            } else {
                window.contentView = NSHostingView(rootView: PlaybackView(player: player,
                    dolbyOrbit: dolbyOrbit, raOrbit: raOrbit))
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
                let speakerMonitor = mpegH || isVivid || player.isChannelAudio
                if isVivid {
                    require(player.layout == player.availableSpeakerLayouts.max { $0.channels < $1.channels },
                                 "Each Audio Vivid file must default to its highest supported layout")
                    player.layout = player.availableSpeakerLayouts.first!
                } else if !mpegH {
                    require(player.layout.name == "9.1.6",
                                 "Leaving Audio Vivid must restore the Atmos layout")
                }
                while Date() < deadline {
                    hosting.layoutSubtreeIfNeeded()
                    if contains(RASphericalMonitorHost.self, in: hosting) == speakerMonitor &&
                        contains(SpeakerRoomSceneHost.self, in: hosting) != speakerMonitor { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                require(!player.isClassifyingInput && player.isMPEGH == mpegH && player.isADMBWF == isADM && player.isAudioVivid == isVivid)
                require(contains(RASphericalMonitorHost.self, in: hosting) == speakerMonitor,
                             "\(url.lastPathComponent) fullscreen=\(fullscreen): speaker input must select WalkMix")
                require(contains(SpeakerRoomSceneHost.self, in: hosting) != speakerMonitor,
                             "Object and channel inputs must select their respective monitors")
                require(window.contentView === hosting,
                             "Changing format must update the unified player without replacing its page")
            }
            print("PASS \(fullscreen ? "full-window" : "normal") player automatically routes raw MPEG-H, MP4, Audio Vivid, conventional E-AC-3 and ADM BWF")
        }
    }

    @MainActor static func verifyImmersiveLyrics() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 400, height: 600))
        window.contentView = canvas
        defer { canvas.suspend(); window.close() }
        let document = PlaybackLyricsDocument("[00:00]First lyric\n[00:10]Second lyric\n[00:20]Third lyric")
        var sought: Double?
        func configure(immersive: Bool, reduced: Bool = false) {
            canvas.configure(document: document, activeCue: 1, scrollCue: 1,
                canSeek: true, isPresented: true, reduceMotion: reduced, increasedContrast: false,
                seek: { sought = $0 }, playbackTime: { 10.5 }, immersive: immersive)
            canvas.layoutSubtreeIfNeeded()
            canvas.displayFrame(at: CACurrentMediaTime())
        }
        func lyricRows() -> [CALayer] {
            (canvas.layer?.sublayers ?? []).filter { $0.sublayers?.first is LyricsTextLayer }
        }
        configure(immersive: false)
        let normalY = lyricRows()[1].position.y
        let normalText = (lyricRows()[1].sublayers!.first as! LyricsTextLayer).string as! NSAttributedString
        let normalFont = (normalText.attribute(.font, at: 0, effectiveRange: nil) as! NSFont).pointSize
        configure(immersive: true)
        let immersiveY = lyricRows()[1].position.y
        require(abs((immersiveY - normalY) - canvas.bounds.height * 0.405) < 1,
                     "Full-window lyrics must move the reading anchor toward the middle of the pane")
        let enlargedText = (lyricRows()[1].sublayers!.first as! LyricsTextLayer).string as! NSAttributedString
        let enlargedFont = (enlargedText.attribute(.font, at: 0, effectiveRange: nil) as! NSFont).pointSize
        require(abs(enlargedFont - normalFont * 1.2) < 0.1,
                     "Full-window lyrics must enlarge their actual text layout")
        for (index, row) in lyricRows().enumerated() {
            require(row.sublayers![0].opacity == (index == 1 ? 1 : 0) &&
                         row.sublayers![1].opacity == (index == 1 ? 0 : 1),
                         "Only the current lyric must be sharp; previous and upcoming lyrics must be blurred")
        }
        configure(immersive: true, reduced: true)
        require(lyricRows().allSatisfy { $0.sublayers![0].opacity == 1 && $0.sublayers![1].opacity == 0 },
                     "Reduced motion must keep all lyric context sharp")
        configure(immersive: true)
        canvas.scroll(by: -24)
        let scrollTime = CACurrentMediaTime()
        canvas.displayFrame(at: scrollTime)
        require(lyricRows().allSatisfy { $0.sublayers![0].opacity == 1 && $0.sublayers![1].opacity == 0 },
                     "Scrolling lyrics must immediately remove blur from every line")
        for frame in 1...96 { canvas.displayFrame(at: scrollTime + Double(frame) / 120) }
        require(lyricRows()[0].sublayers![1].opacity == 1 && lyricRows()[1].sublayers![1].opacity == 0,
                     "Once scrolling settles, blur must return only to non-current lines")
        require(canvas.activateCue(2) && sought == 20,
                     "Full-window lyrics must retain their original seek timestamps")
        // A fresh playback document must never drop blur during automatic rolls.
        let rolling = PlaybackLyricsDocument("[00:00]Auto first\n[00:10]Auto second\n[00:20]Auto third")
        var playbackTime = 0.5
        func follow(_ cue: Int) {
            canvas.configure(document: rolling, activeCue: cue, scrollCue: cue,
                canSeek: true, isPresented: true, reduceMotion: false, increasedContrast: false,
                seek: { _ in }, playbackTime: { playbackTime }, isPlaying: true, immersive: true)
        }
        follow(0)
        canvas.displayFrame(at: CACurrentMediaTime() + 1)
        playbackTime = 10.5
        follow(1)
        canvas.displayFrame(at: CACurrentMediaTime() + 0.1)
        for (index, row) in lyricRows().enumerated() {
            require(row.sublayers![1].opacity == (index == 1 ? 0 : 1),
                         "Automatic lyric movement must keep every non-current row blurred")
        }
        configure(immersive: false)
        require(abs(lyricRows()[1].position.y - normalY) < 1,
                     "Returning to inspector lyrics must restore the original reading anchor")
        let restoredText = (lyricRows()[1].sublayers!.first as! LyricsTextLayer).string as! NSAttributedString
        require((restoredText.attribute(.font, at: 0, effectiveRange: nil) as! NSFont).pointSize == normalFont,
                     "The ordinary lyric inspector must retain its original font size")
        print("PASS full-window lyrics center the reading anchor, retain seek and restore inspector placement")
    }

    @MainActor static func verifyVolumeControl() {
        let player = PlaybackModel()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 60),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: FullWindowVolumeControl(player: player))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        defer { window.close() }
        func control(in view: NSView) -> PlaybackVolumeSliderControl? {
            if let slider = view as? PlaybackVolumeSliderControl { return slider }
            return view.subviews.lazy.compactMap { control(in: $0) }.first
        }
        let slider = control(in: host)!
        require(slider.isContinuous && !slider.mouseDownCanMoveWindow,
                     "The native volume slider must continuously track gain without dragging the window")
        slider.doubleValue = 0.63
        require(slider.sendAction(slider.action, to: slider.target) && abs(player.volume - 0.63) < 0.001,
                     "Native slider actions must update the actual shared player gain")
        player.toggleMute()
        require(player.volume == 0)
        player.toggleMute()
        require(abs(player.volume - 0.63) < 0.001,
                     "Unmuting must restore the volume set through the native slider")
        slider.doubleValue = 0
        _ = slider.sendAction(slider.action, to: slider.target)
        require(player.volume == 0, "Dragging the volume slider to zero must mute the shared output gain")
        print("PASS native volume tracking updates shared gain, reaches zero and restores the previous volume")
    }

    @MainActor static func verifyAnimatedArtwork() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AnimatedArtwork-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let audio = folder.appendingPathComponent("song.ec3")
        try FileManager.default.copyItem(at: Bundle.main.url(forResource: "PlaybackWarmup", withExtension: "ec3")!, to: audio)
        require(PlaybackMetadataReader.adjacentAnimatedArtwork(for: audio) == nil)
        let video = folder.appendingPathComponent("square_animated_artwork.mp4")
        let encoder = Process()
        encoder.executableURL = Bundle.main.resourceURL!.appendingPathComponent("OpenJOC/ffmpeg")
        encoder.arguments = ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=64x64:rate=12", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000", "-t", "0.5", "-c:v", "h264_videotoolbox", "-allow_sw", "1", "-pix_fmt", "yuv420p", "-c:a", "aac", "-y", video.path]
        try encoder.run(); encoder.waitUntilExit()
        require(encoder.terminationStatus == 0)
        let tall = folder.appendingPathComponent("tall_animated_artwork.mp4")
        try FileManager.default.copyItem(at: video, to: tall)
        let metadata = await PlaybackMetadataReader.read(audio)
        require(metadata.animatedArtworkURL == video, "Import must discover the adjacent video artwork")
        let player = PlaybackModel()
        defer { player.stop(); player.cancelDecodedSessions(); player.cancelObjectSessions() }
        player.addFiles([folder, video, tall])
        try await finishImport(player)
        require(player.files == [audio] && player.metadata[audio]?.animatedArtworkURL == video,
                     "Folder and direct import must exclude square/tall artwork while retaining the square cover")
        for format in [SpatialDecodeFormat.mpegH, .audioVivid] {
            let queue = RADecoderModel(format: format)
            queue.importAudioOrFolders([folder, video, tall])
            let deadline = Date().addingTimeInterval(10)
            while queue.isImporting && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
            require(!queue.isImporting && queue.jobs.map(\.inputURL) == [audio],
                         "Both spatial decode queues must exclude companion videos on direct/folder import")
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 128, height: 128),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let surface = AnimatedArtworkSurface(frame: NSRect(x: 0, y: 0, width: 128, height: 128))
        window.contentView = surface
        window.orderFront(nil)
        defer { surface.stop(); window.close() }
        surface.update(url: video, playing: true)
        let deadline = Date().addingTimeInterval(8)
        while surface.player?.currentItem?.status != .readyToPlay && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let queue = surface.player!
        require(queue.currentItem?.status == .readyToPlay && queue.isMuted && queue.volume == 0,
                     "Animated artwork must decode while keeping its own audio muted")
        try await Task.sleep(for: .milliseconds(1600))
        require((surface.looper?.loopCount ?? 0) >= 1 && queue.rate > 0,
                     "The real half-second video must continue playing across loop boundaries")
        surface.update(url: video, playing: false)
        require(surface.player === queue && queue.rate == 0, "Pausing must retain the current cover frame")
        surface.update(url: video, playing: true)
        require(surface.player === queue, "Resuming must reuse the same player")
        surface.stop()
        require(queue.rate == 0 && queue.items().isEmpty && surface.player == nil && surface.looper == nil,
                     "Leaving the cover must release its queued items and loop player")
        print("PASS adjacent animated cover import, real muted video decoding, looping, pause/resume and cleanup")
    }

    @MainActor static var controlsWindow: NSWindow?
    @MainActor static func previewControls() {
        let player = PlaybackModel()
        player.volume = 0
        let window = NSWindow(contentRect: NSRect(x: 250, y: 180, width: 1000, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        controlsWindow = window
        window.isReleasedWhenClosed = false
        window.title = "Listening Controls Check"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbar = NSToolbar(identifier: "controls-check")
        window.toolbarStyle = .unifiedCompact
        let navigation = WorkspaceNavigation()
        navigation.presentFullscreenPlayback()
        window.contentView = NSHostingView(rootView: ListeningControlsPreview(player: player, navigation: navigation))
        let inputs = CommandLine.arguments.dropFirst(2).map { URL(fileURLWithPath: $0) }
        if !inputs.isEmpty { player.addFiles(inputs) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @MainActor static func finishImport(_ player: PlaybackModel) async throws {
        let deadline = Date().addingTimeInterval(10)
        while player.isImporting && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        require(!player.isImporting, "Import did not finish")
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
        setbuf(stdout, nil)
        if CommandLine.arguments.contains("--controls-preview") {
            NSApplication.shared.setActivationPolicy(.regular)
            Task { @MainActor in previewControls() }
            NSApplication.shared.run()
            return
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL unified player: \(error)"); exit(1) }
        }
        NSApplication.shared.run()
    }
}


/// Uses the production presentation bridge and real callbacks for pointer QA.
/// This isolated window never changes the main application's playback queue.
private struct ListeningControlsPreview: View {
    @ObservedObject var player: PlaybackModel
    @ObservedObject var navigation: WorkspaceNavigation
    @State private var dolbyOrbit = SpeakerMonitorOrbitState()
    @State private var raOrbit = RAMonitorOrbitState()

    var body: some View {
        VStack {
            Text("Controls check workspace")
            Button("全窗口播放") { navigation.presentFullscreenPlayback() }
            Spacer()
            MonitorWindowReveal(presented: navigation.objectMonitorFullscreen,
                reduceMotion: false, fillsWindow: true,
                monitor: monitor, transport: PlaybackTransportView(player: player,
                    playlistPresented: .constant(false), lyricsPresented: .constant(false), showFullscreenMonitor: { navigation.presentFullscreenPlayback() }))
                .frame(height: PlaybackTransportView.height)
        }
        .background(MainWindowControls().frame(width: 0, height: 0))
    }

    @ViewBuilder private var monitor: some View {
        FullWindowPlaybackView(player: player, active: navigation.objectMonitorFullscreen,
            exit: { navigation.objectMonitorFullscreen = false },
            dolbyOrbit: dolbyOrbit, raOrbit: raOrbit)
    }
}
