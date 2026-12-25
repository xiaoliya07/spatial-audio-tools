import Foundation

/// ETSI TS 102 366 V1.4.1 Annex H. Does not claim to authenticate
/// implementation-dependent protection data or locate codec skip fields.
struct EMDF {
    struct Config {
        let sampleOffset: Int?
        let duration: Int?
        let group: Int?
        let codecData: Int?
        let discard: Bool
        let frameAligned: Bool
        let createDuplicate: Bool
        let removeDuplicate: Bool
        let priority: Int?
        let processing: Int?

        init(_ r: inout BitReader) throws {
            let offsetExists = try r.flag()
            sampleOffset = offsetExists ? try r.read(11) : nil
            if offsetExists { try r.skip(1) }
            duration = try r.flag() ? r.variable(11) : nil
            group = try r.flag() ? r.variable(2) : nil
            codecData = try r.flag() ? r.read(8) : nil
            discard = try r.flag()
            frameAligned = !discard && !offsetExists ? try r.flag() : false
            if !discard && !offsetExists && frameAligned {
                createDuplicate = try r.flag(); removeDuplicate = try r.flag()
            } else { createDuplicate = false; removeDuplicate = false }
            if !discard && (offsetExists || frameAligned) {
                priority = try r.read(5); processing = try r.read(2)
            } else { priority = nil; processing = nil }
        }

        var objectRestrictionViolations: [String] {
            var issues: [String] = []
            if duration != nil { issues.append("duratione must be 0") }
            if group == nil { issues.append("groupide must be 1") }
            if codecData == nil { issues.append("codecdatae must be 1") }
            if discard { issues.append("discard_unknown_payload must be 0") }
            if createDuplicate { issues.append("create_duplicate must be 0") }
            if removeDuplicate { issues.append("remove_duplicate must be 0") }
            if let priority, priority != 0 { issues.append("priority must be 0") }
            if let processing, processing != 0 { issues.append("proc_allowed must be 0") }
            return issues
        }
    }
    struct Payload { let id: Int; let config: Config; let data: Data }
    let bitOffset: Int
    let bytes: Int
    let keyID: Int
    let payloads: [Payload]
    let primaryProtection: Data
    let secondaryProtection: Data

    init(frame: Data, bitOffset: Int) throws {
        var sync = try BitReader(frame, start: bitOffset)
        guard try sync.read(16) == 0x5838 else { throw SpecError.invalid("EMDF syncword") }
        bytes = try sync.read(16)
        guard bytes > 0, bytes <= sync.remaining / 8 else { throw SpecError.invalid("EMDF length") }
        var r = try BitReader(frame, start: bitOffset + 32, length: bytes * 8)
        let version = try r.read(2)
        guard version == 0 else { throw SpecError.unsupported("EMDF version \(version)") }
        let key = try r.read(3)
        keyID = key == 7 ? try key + r.variable(3) : key
        var items: [Payload] = []
        while true {
            let index = try r.read(5)
            if index == 0 { break }
            let id = index == 31 ? try index + r.variable(5) : index
            let config = try Config(&r), length = try r.variable(8)
            items.append(Payload(id: id, config: config, data: try r.bytes(length)))
        }
        let primary = try r.read(2), secondary = try r.read(2)
        guard primary != 0 else { throw SpecError.invalid("reserved primary protection length") }
        let sizes = [0, 1, 4, 16]
        primaryProtection = try r.bytes(sizes[primary]); secondaryProtection = try r.bytes(sizes[secondary])
        guard r.remaining < 8, try r.read(r.remaining) == 0 else { throw SpecError.invalid("EMDF padding") }
        payloads = items; self.bitOffset = bitOffset
    }

    /// Diagnostic candidates, including non-byte-aligned carriers. Candidate
    /// detection is deliberately separate from a normative skip-field parser.
    static func candidates(in data: Data, startingAt start: Int, endingAt end: Int? = nil) -> [EMDF] {
        let limit = min(end ?? data.count * 8, data.count * 8)
        guard data.count >= 4, start >= 0, start <= limit - 32 else { return [] }
        // Inspect only the normative carrier range, using one borrowed buffer.
        // A Data subscript for each bit otherwise dominates long seek scans.
        return data.withUnsafeBytes { bytes in
            var result: [EMDF] = []
            for byte in (start / 8)...((limit - 32) / 8) {
                let value = (Int(bytes[byte]) << 16) | (Int(bytes[byte + 1]) << 8) | Int(bytes[byte + 2])
                for shift in max(0, start - byte * 8)...min(7, limit - 32 - byte * 8) {
                    guard ((value >> (8 - shift)) & 0xffff) == 0x5838 else { continue }
                    if let container = try? EMDF(frame: data, bitOffset: byte * 8 + shift),
                       container.bitOffset + 32 + container.bytes * 8 <= limit { result.append(container) }
                }
            }
            return result
        }
    }

    func objectPair() throws -> (oamd: Payload, joc: Payload) {
        let oamd = payloads.filter { $0.id == 11 }, joc = payloads.filter { $0.id == 14 }
        guard oamd.count == 1, joc.count == 1 else { throw SpecError.invalid("OAMD/JOC payload pairing") }
        return (oamd[0], joc[0])
    }

    /// Carrier is bounded to skip ranges found by the actual audio-block parser.
    /// Matching a syncword elsewhere in mantissas/auxiliary data is not enough.
    static func objectCarrier(in data: Data, skips: [Range<Int>]) throws -> EMDF {
        guard let result = try optionalObjectCarrier(in: data, skips: skips) else {
            throw SpecError.invalid("missing paired JOC/OAMD EMDF in audio-block skip fields")
        }
        return result
    }

    static func optionalObjectCarrier(in data: Data, skips: [Range<Int>]) throws -> EMDF? {
        var found: [EMDF] = []
        for range in skips where range.count >= 32 {
            let containers = candidates(in: data, startingAt: range.lowerBound, endingAt: range.upperBound)
            for container in containers where container.bitOffset < range.upperBound &&
                container.bitOffset + 32 + container.bytes * 8 <= range.upperBound {
                if container.payloads.contains(where: { $0.id == 11 || $0.id == 14 }) { found.append(container) }
            }
        }
        if found.isEmpty && skips.count > 1 {
            // A single EMDF may span several skip fields of this syncframe.
            var joined = Data()
            for range in skips {
                guard range.count % 8 == 0 else { throw SpecError.invalid("skip field length") }
                var reader = try BitReader(data, start: range.lowerBound, length: range.count)
                while reader.remaining > 0 { joined.append(UInt8(try reader.read(8))) }
            }
            return try optionalObjectCarrier(in: joined, skips: [0..<(joined.count * 8)])
        }
        if found.isEmpty { return nil }
        guard found.count == 1 else { throw SpecError.invalid("expected one paired JOC/OAMD EMDF in audio-block skip fields, found \(found.count)") }
        _ = try found[0].objectPair()
        return found[0]
    }

    func objectRestrictionViolations() throws -> [String] {
        let pair = try objectPair()
        var issues = pair.oamd.config.objectRestrictionViolations.map { "OAMD: \($0)" }
        issues += pair.joc.config.objectRestrictionViolations.map { "JOC: \($0)" }
        if pair.oamd.config.group != pair.joc.config.group { issues.append("OAMD and JOC groupid must match") }
        return issues
    }
}
