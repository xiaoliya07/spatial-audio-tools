import Foundation

/// Structural OAMD parsing from TS 103 420 5.5.2–5.5.4 / 5.6.0.
/// Preserves each element as a bounded bit slice for its dedicated state parser.
struct OAMDStructure {
    struct Element {
        let id: Int
        let alternateID: Int?
        let discardUnknown: Bool
        let body: BitReader
    }
    let version: Int
    let objectCount: Int
    let dynamicObjectCount: Int
    let bedLabels: [[String]]
    let intermediateObjectCount: Int
    let elements: [Element]

    private static let standardLabels = [
        ["RC_LFE2"], ["RC_LW", "RC_RW"], ["RC_TBL", "RC_TBR"], ["RC_TSL", "RC_TSR"],
        ["RC_TFL", "RC_TFR"], ["RC_LB", "RC_RB"], ["RC_LS", "RC_RS"], ["RC_LFE"], ["RC_C"], ["RC_L", "RC_R"]
    ]
    private static let nonstandardLabels = [
        "RC_LFE2", "RC_RW", "RC_LW", "RC_TBR", "RC_TBL", "RC_TSR", "RC_TSL", "RC_TFR", "RC_TFL",
        "RC_RB", "RC_LB", "RC_RS", "RC_LS", "RC_LFE", "RC_C", "RC_R", "RC_L"
    ]

    static func boundedVariable(_ r: inout BitReader, width: Int, groups: Int) throws -> Int {
        guard (1...16).contains(width), (1...8).contains(groups) else {
            throw SpecError.invalid("OAMD bounded variable shape")
        }
        var value = 0
        for group in 0..<groups {
            let part = try r.read(width)
            guard value <= Int.max - part else { throw SpecError.invalid("OAMD bounded variable overflow") }
            value += part
            let more = try r.flag()
            if !more { return value }
            // Bounded form consumes the last continuation bit, but never
            // reads another group after reaching its stated maximum.
            if group == groups - 1 { return value }
            guard value < (Int.max >> width) else { throw SpecError.invalid("OAMD bounded variable overflow") }
            value = (value + 1) << width
        }
        throw SpecError.invalid("OAMD bounded variable")
    }

    init(_ payload: Data) throws {
        var r = try BitReader(payload)
        var version = try r.read(2)
        if version == 3 { version += try r.read(3) }
        guard version == 0 else { throw SpecError.unsupported("OAMD syntax version \(version)") }
        self.version = version
        var count = try r.read(5)
        if count == 31 { count += try r.read(7) }
        objectCount = count + 1
        var beds: [[String]] = [], intermediate = 0, dynamic = 0
        if try r.flag() {
            let lfe = try r.flag()
            if lfe { beds.append(["RC_LFE"]) }
            dynamic = objectCount - (lfe ? 1 : 0)
        } else {
            let content = try r.read(4)
            if content & 8 != 0 {
                try r.skip(1) // bed distribution; semantics retained for later
                let instances = try r.flag() ? r.read(3) + 2 : 1
                for _ in 0..<instances {
                    if try r.flag() { beds.append(["RC_LFE"]) }
                    else {
                        let standard = try r.flag(), assignment = try r.read(standard ? 10 : 17)
                        var labels: [String] = []
                        for bit in 0..<(standard ? 10 : 17) where assignment & (1 << bit) != 0 {
                            labels += standard ? Self.standardLabels[bit] : [Self.nonstandardLabels[bit]]
                        }
                        guard !labels.isEmpty else { throw SpecError.invalid("empty OAMD bed") }
                        beds.append(labels)
                    }
                }
            }
            if content & 4 != 0 {
                let format = try r.read(3)
                guard format < 6 else { throw SpecError.unsupported("reserved ISF") }
                intermediate = [4,8,10,14,15,30][format]
            }
            if content & 2 != 0 {
                var dynamicBits = try r.read(5)
                if dynamicBits == 31 { dynamicBits += try r.read(7) }
                dynamic = dynamicBits + 1
            }
            if content & 1 != 0 {
                let length = try r.read(4) + 1
                try r.skip(length * 8)
                throw SpecError.unsupported("reserved OAMD program data")
            }
        }
        guard dynamic + intermediate + beds.reduce(0, { $0 + $1.count }) == objectCount else {
            throw SpecError.invalid("OAMD program assignment/count mismatch")
        }
        dynamicObjectCount = dynamic; intermediateObjectCount = intermediate; bedLabels = beds
        let alternate = try r.flag()
        var elementCount = try r.read(4)
        if elementCount == 15 { elementCount += try r.read(5) }
        var elements: [Element] = []
        for _ in 0..<elementCount {
            let id = try r.read(4)
            let bytes = try Self.boundedVariable(&r, width: 4, groups: 4) + 1
            guard bytes <= r.remaining / 8 else { throw SpecError.invalid("OAMD element length") }
            var child = try BitReader(payload, start: r.position, length: bytes * 8)
            let alternateID = alternate ? try child.read(4) : nil
            let discardUnknown = try child.flag()
            elements.append(Element(id: id, alternateID: alternateID, discardUnknown: discardUnknown, body: child))
            try r.skip(bytes * 8)
        }
        guard r.remaining < 8, try r.read(r.remaining) == 0 else { throw SpecError.invalid("OAMD payload padding") }
        self.elements = elements
    }
}
