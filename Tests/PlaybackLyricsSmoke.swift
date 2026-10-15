import AVFoundation
import Foundation

@main
struct PlaybackLyricsSmoke {
    @MainActor static func main() async throws {
        let navigation = WorkspaceNavigation()
        precondition(navigation.playlistPresented && !navigation.lyricsPresented)
        navigation.lyricsPresented = true
        precondition(navigation.inspectorPresented && !navigation.playlistPresented)
        navigation.playlistPresented = false // A stale close must not close the other panel.
        precondition(navigation.lyricsPresented)
        navigation.playlistPresented = true
        precondition(!navigation.lyricsPresented)
        navigation.lyricsPresented = true
        navigation.inspectorPresented = false
        precondition(!navigation.playlistPresented && !navigation.lyricsPresented)
        print("PASS lyrics and playlist share an exclusive, dismissible inspector")

        let timeline = PlaybackLyricsDocument("""
        [ti:Not displayed]
        [ar:Not displayed either]
        [offset:+250]
        [00:10.50]第一句
        [00:02.00][00:20.000]Repeated line
        [00:10.50]翻译
        [00:15.00]
        [01:02:03.125]Long track
        """)
        precondition(timeline.cues.map(\.time) == [1.75, 10.25, 14.75, 19.75, 3722.875])
        precondition(timeline.cues[1].text == "第一句\n翻译")
        precondition(timeline.cues[2].text.isEmpty)
        precondition(timeline.cues.allSatisfy { !$0.text.contains("[") })
        precondition(timeline.activeCueIndex(at: 1.749) == nil)
        precondition(timeline.activeCueIndex(at: 1.75) == 0)
        precondition(timeline.activeCueIndex(at: 10.25) == 1)
        precondition(timeline.activeCueIndex(at: 18) == 2)
        precondition(timeline.activeCueIndex(at: 3800) == 4)
        precondition(timeline.activeCueIndex(at: 3) == 0) // Backward seek.
        precondition(timeline.activeCueIndex(at: .nan) == nil)
        precondition(timeline.scrollCueIndex(at: 1.29, preDelay: 0.45) == nil)
        precondition(timeline.scrollCueIndex(at: 1.30, preDelay: 0.45) == 0)
        precondition(timeline.scrollCueIndex(at: 9.80, preDelay: 0.45) == 1)
        precondition(timeline.scrollCueIndex(at: 10.25, preDelay: 0.45) == 1)
        precondition(timeline.scrollCueIndex(at: 10.25, preDelay: 0) == 1)
        precondition(PlaybackLyricsDocument("[offset:-500]\n[00:01.00]Delayed").cues.first?.time == 1.5)
        let plain = PlaybackLyricsDocument("[ti:Hidden]\nPlain line\n第二行")
        precondition(plain.cues.isEmpty && plain.plainLines == ["Plain line", "第二行"])
        let enhanced = PlaybackLyricsDocument("[00:01.00]<00:01.00>Hello <00:01.50>world\n译文")
        precondition(enhanced.cues.first?.text == "Hello world\n译文")
        let invalid = PlaybackLyricsDocument("[00:99.00]Invalid time\n[00:NaN]Invalid number")
        precondition(invalid.cues.isEmpty)
        print("PASS LRC timestamps, repeat tags, metadata, offsets, translations, interludes, long tracks and backward seeks")

        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let expected = "第一行歌词\nSecond line — café\n\n第三行 🎵"
        let samples: [(String, String, String?, String?)] = [
            ("m4a", "aac", "lyrics", expected),
            ("mp3", "libmp3lame", "lyrics", expected),
            ("flac", "flac", "UNSYNCEDLYRICS", expected),
            ("mka", "flac", "LYRICS-eng", expected),
            ("m4a", "aac", nil, nil),
            ("flac", "flac", "lyrics", " \r\n ")
        ]
        for (index, sample) in samples.enumerated() {
            let (ext, codec, tag, value) = sample
            let file = directory.appendingPathComponent("lyrics-\(index).\(ext)")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: CommandLine.arguments[2])
            var arguments = ["-v", "error", "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo", "-t", "0.1", "-c:a", codec]
            if let tag, let value { arguments += ["-metadata", "\(tag)=\(value)"] }
            // Matroska commonly stores lyrics on the audio stream, not the container.
            if ext == "mka" { arguments += ["-metadata:s:a:0", "LYRICS-eng=\(expected)"] }
            process.arguments = arguments + ["-y", file.path]
            try process.run()
            process.waitUntilExit()
            precondition(process.terminationStatus == 0)
            let lyrics = try await PlaybackLyricsReader.read(file)
            precondition(lyrics == (index < 4 ? expected : nil), "Unexpected lyrics for \(ext): \(String(describing: lyrics))")
            print("PASS \(ext) \(tag ?? "no lyrics"): Unicode, multiline and empty lyric handling")
        }
        let lrcFile = directory.appendingPathComponent("timed-lyrics.m4a")
        let writer = Process()
        writer.executableURL = URL(fileURLWithPath: CommandLine.arguments[2])
        writer.arguments = ["-v", "error", "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo", "-t", "0.1",
                            "-c:a", "aac", "-metadata", "lyrics=[00:01.00]First line\n[00:02.50]第二句", "-y", lrcFile.path]
        try writer.run()
        writer.waitUntilExit()
        precondition(writer.terminationStatus == 0)
        let stored = try await PlaybackLyricsReader.read(lrcFile)
        let storedTimeline = PlaybackLyricsDocument(stored!)
        precondition(storedTimeline.cues.map(\.time) == [1, 2.5])
        precondition(storedTimeline.cues.map(\.text) == ["First line", "第二句"])
        print("PASS embedded M4A LRC tags become timed, timestamp-free lyrics")
        let cancelled = Task { try await PlaybackLyricsReader.read(directory.appendingPathComponent("lyrics-0.m4a")) }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            preconditionFailure("Cancelled reads must not publish stale lyrics")
        } catch is CancellationError { print("PASS cancelled reads cannot return stale lyrics after a track change") }
    }
}
