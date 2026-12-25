import AVFoundation
import Foundation

for path in CommandLine.arguments.dropFirst() {
    let url = URL(fileURLWithPath: path)
    let size = (try FileManager.default.attributesOfItem(atPath: path)[.size] as! NSNumber).int64Value
    let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
    print("Core Audio \(url.lastPathComponent): actual=\(file.length), expected=\((size - 80) / 4)"); fflush(stdout)
    precondition(file.length == (size - 80) / 4, "Core Audio frame count incorrect: \(path)")
    precondition(file.fileFormat.channelCount == 1 && file.fileFormat.sampleRate == 48000)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1)!
    try file.read(into: buffer, frameCount: 1)
    precondition(buffer.frameLength == 1 && buffer.floatChannelData![0][0] == 0.25)
    file.framePosition = file.length - 1
    try file.read(into: buffer, frameCount: 1)
    precondition(buffer.frameLength == 1 && buffer.floatChannelData![0][0] == -0.5, "Core Audio end seek failed: \(path)")
    print("PASS Core Audio \(url.lastPathComponent): \(file.length) frames; first/end markers")
}
