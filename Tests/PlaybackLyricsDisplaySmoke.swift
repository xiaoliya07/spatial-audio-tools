import AppKit
import QuartzCore

@MainActor private final class LyricsDisplayProbe: NSObject {
    let canvas: PlaybackLyricsCanvas
    var timestamps: [Double] = []
    var changedContents = 0
    var link: CADisplayLink?
    var timer: Timer?
    private var previousImage: CGImage?

    init(canvas: PlaybackLyricsCanvas) { self.canvas = canvas }

    @objc func tick(_ link: CADisplayLink) {
        timestamps.append(CACurrentMediaTime())
        if let row = canvas.layer?.sublayers?.first(where: { $0.sublayers?.first is LyricsTextLayer }),
           let contents = row.sublayers?.first?.contents {
            let image = contents as! CGImage
            guard image !== previousImage else { return }
            previousImage = image
            changedContents += 1
        }
    }
}

/// Run a real window and CA commit loop. Manual displayFrame/draw calls miss
/// backing-store allocation, hidden copies and main-thread scheduling stalls.
@main struct PlaybackLyricsDisplaySmoke {
    @MainActor static func main() {
        setbuf(stdout, nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 300, height: 900))
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Lyrics display performance"
        window.contentView = canvas
        let lines = (0..<15).map { index in
            let start = 2 + Double(index) * 4
            return "<p begin=\"\(start)\"><span begin=\"\(start)\" end=\"\(start + 3.5)\">쉽지 않음 내가 쉽게 Easy 明日を待っている</span><span begin=\"\(start + 0.5)\" end=\"\(start + 3.2)\">(Keep singing with me)</span></p>"
        }.joined()
        let document = PlaybackLyricsDocument("<tt xmlns=\"http://www.w3.org/ns/ttml\"><body><div>\(lines)</div></body></tt>")
        let began = CACurrentMediaTime()
        let time: @Sendable () -> Double = { CACurrentMediaTime() - began }
        let configure: @MainActor @Sendable () -> Void = {
            canvas.configure(document: document, activeCue: document.activeCueIndex(at: time()),
                scrollCue: document.scrollCueIndex(at: time(), preDelay: PlaybackLyricsTiming.scrollPreDelay), canSeek: false,
                isPresented: true, reduceMotion: false, increasedContrast: false, seek: { _ in }, playbackTime: time, isPlaying: true)
        }
        configure()
        window.center()
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        let probe = LyricsDisplayProbe(canvas: canvas)
        let link = canvas.displayLink(target: probe, selector: #selector(LyricsDisplayProbe.tick(_:)))
        probe.link = link
        let rate = Float(window.screen?.maximumFramesPerSecond ?? 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        link.add(to: .main, forMode: .common)
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in MainActor.assumeIsolated { configure() } }
        probe.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        let finish = Timer(timeInterval: 10, repeats: false) { _ in
            MainActor.assumeIsolated {
                let samples = probe.timestamps.filter { $0 >= began + 1 }
                let intervals = zip(samples, samples.dropFirst()).map { ($1 - $0) * 1000 }.sorted()
                let fps = Double(samples.count - 1) / (samples.last! - samples.first!)
                let p95 = intervals[Int(Double(intervals.count - 1) * 0.95)]
                print(String(format: "LIVE display callbacks %.1f / %.0f Hz; interval p95 %.2f ms; first-row paint updates %d",
                             fps, rate, p95, probe.changedContents))
                precondition(fps >= Double(rate) * 0.85, "Visible lyric animation must keep up with the display")
                precondition(probe.changedContents > 100, "Text contents must keep advancing while the window scrolls")
                probe.link?.invalidate()
                probe.timer?.invalidate()
                canvas.suspend()
                window.close()
                app.stop(nil)
                if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                    modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                    subtype: 0, data1: 0, data2: 0) {
                    app.postEvent(wake, atStart: true)
                }
            }
        }
        RunLoop.main.add(finish, forMode: .common)
        app.run()
    }
}
