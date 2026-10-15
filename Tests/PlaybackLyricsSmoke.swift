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
        let cancelled = Task { try await PlaybackLyricsReader.read(directory.appendingPathComponent("lyrics-0.m4a")) }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            preconditionFailure("Cancelled reads must not publish stale lyrics")
        } catch is CancellationError { print("PASS cancelled reads cannot return stale lyrics after a track change") }
    }
}
