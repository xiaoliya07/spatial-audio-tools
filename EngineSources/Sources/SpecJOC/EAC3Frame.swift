import Foundation

/// ETSI TS 102 366 V1.4.1 E.1.2.1 / E.1.2.2.
struct EAC3Frame {
    let streamType: Int
    let substreamID: Int
    let bytes: Int
    let sampleRate: Int
    let blocks: Int
    let channelMap: Int?
    let channelMode: Int
    let hasLFE: Bool
    let bitstreamID: Int
    let addBSI: Data
    let audioFrameBitOffset: Int
    var samples: Int { blocks * 256 }
    var extensionTypeA: Bool { addBSI.first.map { ($0 & 1) != 0 } ?? false }
    var complexity: Int? { extensionTypeA && addBSI.count >= 2 ? Int(addBSI[addBSI.startIndex + 1]) : nil }

    init(_ data: Data) throws {
        var r = try BitReader(data)
        guard try r.read(16) == 0x0b77 else { throw SpecError.invalid("E-AC-3 syncword") }
        streamType = try r.read(2); substreamID = try r.read(3)
        guard streamType < 3 else { throw SpecError.invalid("reserved E-AC-3 stream type") }
        bytes = (try r.read(11) + 1) * 2
        guard bytes <= data.count else { throw SpecError.invalid("frame length") }
        // No metadata read may escape the size signalled in this syncframe.
        r = try BitReader(data, start: 32, length: bytes * 8 - 32)
        let fscod = try r.read(2), numblkscod: Int
        if fscod == 3 {
            let half = try r.read(2)
            guard half < 3 else { throw SpecError.invalid("reserved half sample rate") }
            sampleRate = [24_000, 22_050, 16_000][half]; numblkscod = 3
        } else {
            sampleRate = [48_000, 44_100, 32_000][fscod]; numblkscod = try r.read(2)
        }
        blocks = [1, 2, 3, 6][numblkscod]
        channelMode = try r.read(3); hasLFE = try r.flag(); bitstreamID = try r.read(5)
        guard (11...16).contains(bitstreamID) else { throw SpecError.unsupported("AC-3 or reserved bitstream ID \(bitstreamID)") }
        try r.skip(5) // dialnorm
        if try r.flag() { try r.skip(8) }
        if channelMode == 0 {
            try r.skip(5)
            if try r.flag() { try r.skip(8) }
        }
        if streamType == 1, try r.flag() { channelMap = try r.read(16) } else { channelMap = nil }
        if try r.flag() { // mixmdate
            if channelMode > 2 { try r.skip(2) }
            if channelMode > 2 && channelMode & 1 != 0 { try r.skip(6) }
            if channelMode & 4 != 0 { try r.skip(6) }
            if hasLFE, try r.flag() { try r.skip(5) }
            if streamType == 0 {
                if try r.flag() { try r.skip(6) }
                if channelMode == 0, try r.flag() { try r.skip(6) }
                if try r.flag() { try r.skip(6) }
                let definition = try r.read(2)
                if definition == 1 { try r.skip(5) }
                if definition == 2 { try r.skip(12) }
                if definition == 3 {
                    throw SpecError.unsupported("mixing option 4 bit padding requires dedicated syntax support")
                }
                if channelMode < 2 {
                    if try r.flag() { try r.skip(14) }
                    if channelMode == 0, try r.flag() { try r.skip(14) }
                }
                if try r.flag() {
                    if numblkscod == 0 { try r.skip(5) }
                    else {
                        for _ in 0..<blocks { if try r.flag() { try r.skip(5) } }
                    }
                }
            }
        }
        if try r.flag() { // infomdate
            try r.skip(5)
            if channelMode == 2 { try r.skip(4) }
            if channelMode >= 6 { try r.skip(2) }
            if try r.flag() { try r.skip(8) }
            if channelMode == 0, try r.flag() { try r.skip(8) }
            if fscod < 3 { try r.skip(1) }
        }
        if streamType == 0 && numblkscod != 3 { try r.skip(1) }
        if streamType == 2 {
            let hasBlockID = numblkscod == 3 ? true : try r.flag()
            if hasBlockID { try r.skip(6) }
        }
        if try r.flag() {
            let count = try r.read(6) + 1
            addBSI = try r.bytes(count)
        } else { addBSI = Data() }
        audioFrameBitOffset = r.position
        if extensionTypeA {
            guard let complexity, complexity > 0 && complexity <= 16 else {
                throw SpecError.invalid("TS 103 420 complexity index")
            }
        }
    }
}
