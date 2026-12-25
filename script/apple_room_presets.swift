import AVFoundation
import CryptoKit

var presets: [(String, AVAudioUnitReverbPreset)] = [
    ("smallRoom", .smallRoom), ("mediumRoom", .mediumRoom), ("largeRoom", .largeRoom),
    ("mediumHall", .mediumHall), ("largeHall", .largeHall), ("plate", .plate),
    ("mediumChamber", .mediumChamber), ("largeChamber", .largeChamber),
    ("cathedral", .cathedral), ("largeRoom2", .largeRoom2), ("mediumHall2", .mediumHall2),
    ("mediumHall3", .mediumHall3), ("largeHall2", .largeHall2)
]
if #available(macOS 27, *) {
    presets.append(("outdoorGeneral", .outdoorGeneral))
}

func render(preset: AVAudioUnitReverbPreset?, destination: URL?) throws -> SHA256.Digest {
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    let environment = AVAudioEnvironmentNode()
    let mono = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    let stereo = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!

    engine.attach(player)
    engine.attach(environment)
    engine.connect(player, to: environment, format: mono)
    engine.connect(environment, to: engine.mainMixerNode, format: stereo)
    player.position = AVAudio3DPoint(x: 0, y: 0, z: -1)
    player.reverbBlend = 1
    environment.reverbParameters.enable = true
    if let preset {
        environment.reverbParameters.loadFactoryReverbPreset(preset)
    }

    let impulse = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 1)!
    impulse.frameLength = 1
    impulse.floatChannelData![0][0] = 0.5
    try engine.enableManualRenderingMode(.offline, format: stereo, maximumFrameCount: 1024)
    try engine.start()
    player.scheduleBuffer(impulse)
    player.play()

    let output = try destination.map { try AVAudioFile(forWriting: $0, settings: stereo.settings) }
    let buffer = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 1024)!
    var hash = SHA256()
    let totalFrames: Int64 = 192_000
    while engine.manualRenderingSampleTime < totalFrames {
        let frames = AVAudioFrameCount(min(1024, totalFrames - engine.manualRenderingSampleTime))
        let status = try engine.renderOffline(frames, to: buffer)
        guard status == .success else {
            throw NSError(domain: "AppleRoomPresets", code: status.rawValue)
        }
        for channel in 0..<Int(stereo.channelCount) {
            let samples = buffer.floatChannelData![channel]
            hash.update(bufferPointer: UnsafeRawBufferPointer(
                start: samples, count: Int(buffer.frameLength) * MemoryLayout<Float>.size
            ))
        }
        try output?.write(from: buffer)
    }
    return hash.finalize()
}

let args = Array(CommandLine.arguments.dropFirst())
if args == ["--list"] {
    print((["default"] + presets.map { $0.0 }).joined(separator: "\n"))
} else if args == ["--verify"] {
    let environment = AVAudioEnvironmentNode()
    let room = environment.reverbParameters
    print("Fresh environment: enabled=\(room.enable), level=\(room.level) dB")
    let defaultHash = try render(preset: nil, destination: nil)
    var signatures = Set<SHA256.Digest>()
    for (name, preset) in presets {
        let hash = try render(preset: preset, destination: nil)
        signatures.insert(hash)
        print("\(name) \(hash)\(hash == defaultHash ? " (matches default)" : "")")
    }
    print("\(signatures.count) distinct renders for \(presets.count) explicit presets")
} else if args.count == 2, args[0] == "default" || presets.contains(where: { $0.0 == args[0] }) {
    let preset = presets.first { $0.0 == args[0] }?.1
    let output = URL(fileURLWithPath: args[1])
    _ = try render(preset: preset, destination: output)
    print(output.path)
} else {
    print("Usage: swift script/apple_room_presets.swift --list | --verify | PRESET OUTPUT.wav")
    exit(2)
}
