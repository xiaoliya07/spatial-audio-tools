import Foundation

/// Ordinary seekable ISO BMFF. No subprocesses, FFmpeg, or decoder dependencies.
/// ISO/IEC 14496-12 sample tables; ETSI TS 103 420 V1.2.1 Annex C.
struct ISOBaseMedia {
    struct Box { let type: String; let payload: Range<Int>; let whole: Range<Int> }
    struct Sample { let range: Range<Int>; let duration: UInt32 }
    struct Track {
        let id: UInt32
        let timescale: UInt32
        let samples: [Sample]
        let dec3: Data
    }
    let data: Data

    init(data: Data) { self.data = data.startIndex == 0 ? data : Data(data) }

    func u32(_ offset: Int) throws -> UInt32 {
        guard offset >= 0, offset <= data.count - 4 else { throw SpecError.truncated(offset >= 0 ? min(offset, data.count) * 8 : 0) }
        let start = data.startIndex + offset
        return data[start..<start + 4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }
    func u64(_ offset: Int) throws -> UInt64 {
        guard offset >= 0, offset <= data.count - 8 else { throw SpecError.truncated(offset >= 0 ? min(offset, data.count) * 8 : 0) }
        let start = data.startIndex + offset
        return data[start..<start + 8].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }
    func boxes(in range: Range<Int>) throws -> [Box] {
        guard range.lowerBound >= 0, range.upperBound <= data.count else { throw SpecError.invalid("box range") }
        var cursor = range.lowerBound, result: [Box] = []
        while cursor < range.upperBound {
            guard range.upperBound - cursor >= 8 else { throw SpecError.invalid("partial box header") }
            let size = try u32(cursor)
            let type = String(decoding: data[cursor + 4..<cursor + 8], as: UTF8.self)
            let header = size == 1 ? 16 : 8
            guard range.upperBound - cursor >= header else { throw SpecError.invalid("partial extended box") }
            let count = size == 1 ? try u64(cursor + 8) : size == 0 ? UInt64(range.upperBound - cursor) : UInt64(size)
            guard count >= UInt64(header), count <= UInt64(range.upperBound - cursor) else {
                throw SpecError.invalid("\(type) exceeds containing box")
            }
            let end = cursor + Int(count)
            result.append(Box(type: type, payload: cursor + header..<end, whole: cursor..<end))
            cursor = end
        }
        return result
    }
    func child(_ type: String, in range: Range<Int>) throws -> Box {
        let matches = try boxes(in: range).filter { $0.type == type }
        guard matches.count == 1 else { throw SpecError.invalid("expected one \(type) box") }
        return matches[0]
    }
    func word(_ box: Box, _ relative: Int) throws -> UInt32 {
        guard relative >= 0, relative <= box.payload.count - 4 else { throw SpecError.invalid("\(box.type) field boundary") }
        return try u32(box.payload.lowerBound + relative)
    }
    func entries(_ box: Box, stride: Int, prefix: Int = 8) throws -> Int {
        guard stride > 0, prefix >= 0 else { throw SpecError.invalid("\(box.type) table stride") }
        let count = Int(try word(box, 4))
        guard box.payload.count >= prefix, count <= (box.payload.count - prefix) / stride,
              count * stride == box.payload.count - prefix else { throw SpecError.invalid("\(box.type) table length") }
        return count
    }

    func eac3Track() throws -> Track {
        let top = try boxes(in: 0..<data.count)
        guard !top.contains(where: { $0.type == "moof" }) else { throw SpecError.unsupported("fragmented ISO BMFF") }
        let media = top.filter { $0.type == "mdat" }.map(\.payload)
        let moov = try child("moov", in: 0..<data.count)
        var candidates: [Track] = []
        for trak in try boxes(in: moov.payload).filter({ $0.type == "trak" }) {
            let mdia = try child("mdia", in: trak.payload)
            let handler = try child("hdlr", in: mdia.payload)
            guard try word(handler, 8) == 0x736f756e else { continue }
            let minf = try child("minf", in: mdia.payload)
            let stbl = try child("stbl", in: minf.payload)
            let stsd = try child("stsd", in: stbl.payload)
            guard stsd.payload.count >= 8 else { throw SpecError.invalid("stsd header") }
            let descriptions = try boxes(in: stsd.payload.lowerBound + 8..<stsd.payload.upperBound)
            guard descriptions.count == Int(try word(stsd, 4)) else { throw SpecError.invalid("stsd count") }
            let selected = descriptions.enumerated().filter { $0.element.type == "ec-3" }
            guard !selected.isEmpty else { continue }
            guard selected.count == 1 else { throw SpecError.unsupported("multiple E-AC-3 descriptions") }
            let entry = selected[0].element
            guard entry.payload.count >= 28, data[entry.payload.lowerBound + 8] == 0,
                  data[entry.payload.lowerBound + 9] == 0 else { throw SpecError.unsupported("versioned AudioSampleEntry") }
            let dec3 = try child("dec3", in: entry.payload.lowerBound + 28..<entry.payload.upperBound)
            let header = try child("tkhd", in: trak.payload)
            let mdhd = try child("mdhd", in: mdia.payload)
            guard let tv = data[header.payload].first, let mv = data[mdhd.payload].first,
                  tv <= 1, mv <= 1 else { throw SpecError.invalid("track header version") }
            let id = try word(header, tv == 1 ? 20 : 12)
            let timescale = try word(mdhd, mv == 1 ? 20 : 12)
            guard timescale > 0 else { throw SpecError.invalid("zero timescale") }

            let stsz = try child("stsz", in: stbl.payload)
            let fixedSize = Int(try word(stsz, 4)), sampleCount = Int(try word(stsz, 8))
            guard sampleCount > 0, sampleCount <= data.count / 2 else { throw SpecError.invalid("sample count") }
            guard stsz.payload.count == 12 + (fixedSize == 0 ? sampleCount * 4 : 0) else { throw SpecError.invalid("stsz table length") }
            let sizes = try (0..<sampleCount).map { fixedSize == 0 ? Int(try word(stsz, 12 + $0 * 4)) : fixedSize }

            let stts = try child("stts", in: stbl.payload)
            let runCount = try entries(stts, stride: 8)
            var durations: [UInt32] = []; durations.reserveCapacity(sampleCount)
            for i in 0..<runCount {
                let count = Int(try word(stts, 8 + i * 8)), duration = try word(stts, 12 + i * 8)
                guard count > 0, count <= sampleCount - durations.count, duration > 0 else { throw SpecError.invalid("stts sample run") }
                durations.append(contentsOf: repeatElement(duration, count: count))
            }
            guard durations.count == sampleCount else { throw SpecError.invalid("stts and stsz disagree") }

            let offsetBoxes = try boxes(in: stbl.payload).filter { ["stco", "co64"].contains($0.type) }
            guard offsetBoxes.count == 1 else { throw SpecError.invalid("chunk offset table") }
            let offsetsBox = offsetBoxes[0], width = offsetsBox.type == "co64" ? 8 : 4
            let chunkCount = try entries(offsetsBox, stride: width)
            let offsets = try (0..<chunkCount).map { index -> Int in
                let start = offsetsBox.payload.lowerBound + 8 + width * index
                let offset = width == 8 ? try u64(start) : UInt64(try u32(start))
                guard offset <= UInt64(data.count) else { throw SpecError.invalid("chunk offset") }
                return Int(offset)
            }
            let stsc = try child("stsc", in: stbl.payload)
            let mapCount = try entries(stsc, stride: 12)
            var mapping: [(first: Int, count: Int)] = []
            for i in 0..<mapCount {
                let first = Int(try word(stsc, 8 + i * 12)), count = Int(try word(stsc, 12 + i * 12))
                let description = Int(try word(stsc, 16 + i * 12))
                guard first >= 1, first <= chunkCount, first > (mapping.last?.first ?? 0), count > 0,
                      description == selected[0].offset + 1 else { throw SpecError.invalid("stsc mapping") }
                mapping.append((first, count))
            }
            guard mapping.first?.first == 1 else { throw SpecError.invalid("first chunk mapping") }
            var samples: [Sample] = []; samples.reserveCapacity(sampleCount)
            var map = 0
            for (i, offset) in offsets.enumerated() {
                while map + 1 < mapping.count, mapping[map + 1].first <= i + 1 { map += 1 }
                guard mapping[map].count <= sampleCount - samples.count else { throw SpecError.invalid("too many chunk samples") }
                var cursor = offset
                for _ in 0..<mapping[map].count {
                    let index = samples.count, size = sizes[index]
                    guard size > 0, size <= data.count - cursor else { throw SpecError.invalid("sample extent") }
                    let range = cursor..<cursor + size
                    guard media.contains(where: { $0.lowerBound <= range.lowerBound && range.upperBound <= $0.upperBound }) else {
                        throw SpecError.invalid("sample outside mdat")
                    }
                    samples.append(Sample(range: range, duration: durations[index])); cursor += size
                }
            }
            guard samples.count == sampleCount else { throw SpecError.invalid("unmapped samples") }
            let sorted = samples.map(\.range).sorted { $0.lowerBound < $1.lowerBound }
            for i in sorted.indices.dropFirst() {
                guard sorted[i - 1].upperBound <= sorted[i].lowerBound else { throw SpecError.invalid("overlapping samples") }
            }
            candidates.append(Track(id: id, timescale: timescale, samples: samples, dec3: Data(data[dec3.payload])))
        }
        guard candidates.count == 1 else { throw SpecError.unsupported("requires exactly one E-AC-3 track") }
        return candidates[0]
    }
}
