import Foundation

/// TS 103 420 clause 5. Coordinates here retain the transmitted room domain:
/// X/Y 0...1 (Y=0 is front), Z -1...1. ADM conversion happens at the writer.
struct OAMDProperties: Codable, Equatable {
    var active = false
    var gain = 0.0 // linear amplitude; zero is the normative -infinity default
    var priority = 0.0
    var x = 0.5, y = 0.5, z = 0.0
    var width = 0.0, depth = 0.0, height = 0.0
    var zones = 0
    var elevation = true
    var screen = false
    var screenFactor = 0.0, depthFactor = 1.0
    var distance: Double? = 1.0 // nil = infinity, never a JSON non-finite value
    var snap = false
    var divergence = 0.0

    func interpolated(from old: Self, fraction: Double) -> Self {
        let t = min(1, max(0, fraction))
        func lerp(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        var result = self
        result.x = lerp(old.x, x); result.y = lerp(old.y, y); result.z = lerp(old.z, z)
        result.gain = lerp(old.gain, gain)
        result.width = lerp(old.width, width); result.depth = lerp(old.depth, depth)
        result.height = lerp(old.height, height); result.divergence = lerp(old.divergence, divergence)
        return result
    }
}

enum OAMDIdentity: Codable, Equatable {
    case bed(instance: Int, label: String)
    case intermediate(index: Int)
    case dynamic(index: Int)

    var isDynamic: Bool { if case .dynamic = self { true } else { false } }
    var name: String {
        switch self {
        case .bed(_, let label): label
        case .intermediate(let index): "ISF \(index + 1)"
        case .dynamic(let index): String(format: "Object %02d", index + 1)
        }
    }
}

struct OAMDUpdate: Codable, Equatable {
    let sample: Int64
    let rampSamples: Int
    let target: OAMDProperties
}

struct OAMDFrameState {
    let identities: [OAMDIdentity]
    let updates: [[OAMDUpdate]] // same OAMD bed/ISF/dynamic order as transmitted
    let trim: OAMDTrim?
    /// Only extended divergence may reuse a value from the previous frame;
    /// block-zero basic/render fields are fully transmitted (5.6.4/5.6.6).
    var requiresPreviousDivergence = false
}

struct OAMDTrim: Codable, Equatable {
    struct UninterpretedElement: Codable, Equatable {
        /// MSB-first element body, including its original padding. The last
        /// byte is zero-padded for storage; bitCount retains the exact boundary.
        let body: Data
        let bitCount: Int
        let reason: String
    }
    struct Configuration: Codable, Equatable {
        var defaultTrim = true
        var disabled = false
        var centre: Int?, surround: Int?, height: Int?
        // Signed numerators; the decoded balance is numerator / 16 (5.6.5.10/12).
        var topBottomBalance: Int?, listenerBalance: Int?

        var mode: Int { defaultTrim ? 0 : disabled ? 1 : 2 }
        static let decibels: [Double] = [6,3,1.5,0.75,-0.75,-1.5,-3,-4.5,-6,-7.5,-9,-10.5,-12,-13.5,-16,-36]
        var description: String {
            if mode == 0 { return "default" }
            if mode == 1 { return "disabled" }
            var fields: [String] = []
            for (name, code) in [("centre", centre), ("surround", surround), ("height", height)] {
                if let code { fields.append("\(name)=\(Self.decibels[code]) dB") }
            }
            for (name, value) in [("top/bottom balance", topBottomBalance), ("listener balance", listenerBalance)] {
                if let value { fields.append("\(name)=\(Double(value) / 16)") }
            }
            return "custom" + (fields.isEmpty ? " (no transmitted values)" : " (\(fields.joined(separator: ", ")))")
        }
    }
    var warp = 0
    var mode: Int? = 0 // nil when a bounded element has unknown renderer semantics
    var configurations: [Configuration] = []
    var disabledObjects: [Bool] = []
    var uninterpretedElement: UninterpretedElement?
    /// Exact MSB-first bytes and bit length of the known trim element body,
    /// excluding the enclosing OAMD element's discard-unknown flag.
    var originalElementBody: Data?
    var originalElementBodyBitCount: Int?

    /// TS 103 420 5.6.5.4 disables renderer trim, not object audio. The
    /// monitor can consume untrimmed object essence with all valid trim
    /// modes while keeping the original state outside its ADM transport.
    /// This does not make a lossless ADM export possible.
    func validateObjectMonitor(sample: Int64) throws {
        // An opaque renderer-only element is retained, never treated as a
        // default/no-warp value. Object PCM and raw positions do not use it.
        if uninterpretedElement != nil { return }
        guard (0...1).contains(warp), let mode, (0...2).contains(mode) else {
            throw SpecError.unsupported("reserved OAMD trim control at sample \(sample)")
        }
    }

    var hasDisabledTrim: Bool {
        mode == 1 || (mode == 2 && configurations.contains { $0.disabled }) || disabledObjects.contains(true)
    }

    var requiresRendererProcessing: Bool {
        uninterpretedElement != nil || warp != 0 || hasDisabledTrim || (mode == 2 && configurations.contains { $0.mode == 2 })
    }

    /// Annex B does not define an ADM mapping for layout-dependent custom trims.
    /// A custom global mode with every configuration overriding it to default
    /// is still default trim; the mere presence of nine entries is not a failure.
    func validateADMConversion(sample: Int64) throws {
        if let unknown = uninterpretedElement { throw SpecError.unsupported(unknown.reason + " at sample \(sample); original trim preserved for object monitoring only") }
        var reasons: [String] = []
        if warp != 0 { reasons.append("warp_mode=\(warp) (OAMD Y position must be multiplied by 2 before rendering)") }
        if mode == 1 { reasons.append("global trim disabled") }
        if mode == 2 {
            for (index, config) in configurations.enumerated() where config.mode != 0 {
                reasons.append("configuration[\(index)]=\(config.description)")
            }
        }
        let disabled = disabledObjects.indices.filter { disabledObjects[$0] }.map { String($0 + 1) }
        if !disabled.isEmpty { reasons.append("trim disabled for OAMD entities \(disabled.joined(separator: ","))") }
        guard reasons.isEmpty else {
            throw SpecError.unsupported("OAMD trim at sample \(sample): \(reasons.joined(separator: "; ")). TS 103 420 Annex B does not specify an equivalent ADM mapping; these renderer controls cannot be replaced with object gain. Object PCM reconstruction is a separate stage.")
        }
    }
}

/// Stateful bounded parser. A rejected frame leaves all previous state intact.
struct OAMDStateDecoder {
    enum TrimPolicy { case strict, monitorPreserveReservedWarp }
    enum Carrier { case eac3, truehd }
    private let trimPolicy: TrimPolicy
    private let carrier: Carrier

    init(trimPolicy: TrimPolicy = .strict, carrier: Carrier = .eac3) {
        self.trimPolicy = trimPolicy
        self.carrier = carrier
    }

    private struct Coded {
        var properties = OAMDProperties()
        var x = 31, y = 31, z = 0
        var differential = false
        mutating func position(_ extended: [Int] = [0, 0, 0]) {
            properties.x = min(1, max(0, Double(x) / 62 + Double(extended[0]) / 310))
            properties.y = min(1, max(0, Double(y) / 62 + Double(extended[1]) / 310))
            let zValue = Double(z) / 15 + Double(extended[2]) / 75
            properties.z = differential ? min(1, max(-1, zValue)) : zValue
        }
    }
    private var previous: [Coded] = []
    private var identities: [OAMDIdentity] = []
    private var previousFrameSample: Int64?
    private var previousTrim: OAMDTrim?

    mutating func decode(_ structure: OAMDStructure, frameSample: Int64) throws -> OAMDFrameState {
        var candidate = self
        let result = try candidate.parse(structure, frameSample: frameSample)
        self = candidate
        return result
    }

    private mutating func parse(_ structure: OAMDStructure, frameSample: Int64) throws -> OAMDFrameState {
        guard frameSample >= 0, frameSample <= Int64.max - 4096 else { throw SpecError.invalid("OAMD frame timestamp") }
        if let previousFrameSample {
            let continuous = switch carrier {
            case .eac3: frameSample == previousFrameSample + 1536
            case .truehd: frameSample > previousFrameSample
            }
            guard continuous else { throw SpecError.invalid("OAMD frame discontinuity; reset and preroll before seeking") }
        }
        let newIdentities = structure.bedLabels.enumerated().flatMap { instance, labels in
            labels.map { OAMDIdentity.bed(instance: instance, label: $0) }
        } + (0..<structure.intermediateObjectCount).map { OAMDIdentity.intermediate(index: $0) }
          + (0..<structure.dynamicObjectCount).map { OAMDIdentity.dynamic(index: $0) }
        guard identities.isEmpty || identities == newIdentities else { throw SpecError.unsupported("OAMD program assignment changed") }
        if previous.isEmpty { previous = Array(repeating: Coded(), count: structure.objectCount) }
        identities = newIdentities
        let objects = structure.elements.filter { $0.id == 1 }
        guard objects.count == 1 else { throw SpecError.unsupported("OAMD needs exactly one default object element") }
        for element in structure.elements {
            guard element.alternateID == nil || element.alternateID == 0 else { throw SpecError.unsupported("alternate OAMD element") }
            if ![1, 2, 5].contains(element.id), !element.discardUnknown { throw SpecError.unsupported("preserved unknown OAMD element \(element.id)") }
        }
        var r = objects[0].body
        let offset: Int
        switch try r.read(2) {
        case 0: offset = 0
        case 1: offset = try [8,16,18,24][r.read(2)]
        case 2: offset = try r.read(5)
        default: throw SpecError.unsupported("reserved OAMD sample offset")
        }
        let count = try r.read(3) + 1
        var timing: [(Int64, Int)] = []
        for _ in 0..<count {
            let sample = frameSample + Int64(offset + (try r.read(6)) * 32)
            let ramp: Int
            switch try r.read(2) {
            case 0: ramp = 0
            case 1: ramp = 512
            case 2: ramp = 1536
            default:
                ramp = try r.flag() ? [32,64,128,256,320,480,1000,1001,1024,1600,1601,1602,1920,2000,2002,2048][r.read(4)] : r.read(11)
            }
            guard timing.last.map({ sample > $0.0 }) ?? true else { throw SpecError.invalid("OAMD update times must increase") }
            timing.append((sample, ramp))
        }
        if try !r.flag() { try r.skip(5) }
        var coded = Array(repeating: [Coded](), count: structure.objectCount)
        for object in 0..<structure.objectCount {
            for block in 0..<count {
                var state = block == 0 ? previous[object] : coded[object][block - 1]
                state.properties.active = try !r.flag()
                let basic = !state.properties.active ? 0 : block == 0 ? 1 : try r.read(2)
                if basic == 0 { state.properties.gain = 0; state.properties.priority = 0 }
                if basic == 1 || basic == 3 {
                    let mask = basic == 1 ? 3 : try r.read(2)
                    if mask & 2 != 0 {
                        switch try r.read(2) {
                        case 0: state.properties.gain = 1
                        case 1: state.properties.gain = 0
                        case 2:
                            let code = try r.read(6), db = code < 15 ? 15 - code : 14 - code
                            state.properties.gain = pow(10, Double(db) / 20)
                        default: state.properties.gain = object == 0 ? 1 : coded[object - 1][block].properties.gain
                        }
                    }
                    if mask & 1 != 0 { state.properties.priority = try r.flag() ? 1 : Double(r.read(5)) / 32 }
                }
                let render = !state.properties.active || !identities[object].isDynamic ? 0 : block == 0 ? 1 : try r.read(2)
                if render == 0 {
                    let basic = state.properties
                    state = Coded()
                    state.properties.active = basic.active; state.properties.gain = basic.gain; state.properties.priority = basic.priority
                }
                if render == 1 || render == 3 { try Self.render(&r, state: &state, block: block, status: render) }
                if try r.flag() { let size = try r.read(4) + 1; try r.skip(size * 8) }
                coded[object].append(state)
            }
        }
        try Self.padding(&r)
        let trims = structure.elements.filter { $0.id == 2 }
        guard trims.count <= 1 else { throw SpecError.unsupported("multiple trim elements") }
        if let element = trims.first { previousTrim = try Self.trim(element.body, objects: structure.objectCount, sample: frameSample, policy: trimPolicy) }
        let extensions = structure.elements.filter { $0.id == 5 }
        guard extensions.count <= 1 else { throw SpecError.unsupported("multiple extended object elements") }
        var requiresPreviousDivergence = false
        if let element = extensions.first {
            requiresPreviousDivergence = try Self.extended(element.body, coded: &coded, previous: previous, identities: identities)
        }
        else {
            for object in coded.indices { for block in coded[object].indices { coded[object][block].properties.divergence = 0 } }
        }
        previous = coded.map { $0.last! }
        previousFrameSample = frameSample
        return OAMDFrameState(identities: identities, updates: coded.map { values in
            values.enumerated().map { block, state in OAMDUpdate(sample: timing[block].0, rampSamples: timing[block].1, target: state.properties) }
        }, trim: previousTrim, requiresPreviousDivergence: requiresPreviousDivergence)
    }

    private static func signed(_ r: inout BitReader, _ bits: Int) throws -> Int {
        let raw = try r.read(bits); return raw & (1 << (bits - 1)) == 0 ? raw : raw - (1 << bits)
    }

    private static func render(_ r: inout BitReader, state: inout Coded, block: Int, status: Int) throws {
        // Use the explicit MSB assignments in semantic Table 31 (5.6.4.13).
        // The 5.5.11 pseudocode labels the same four array indices in reverse.
        // No heuristic retry with a different mask interpretation is performed.
        let mask = status == 1 ? 15 : try r.read(4)
        if mask & 8 != 0 {
            state.differential = block == 0 ? false : try r.flag()
            if state.differential {
                state.x = min(62, max(0, state.x + (try signed(&r, 3))))
                state.y = min(62, max(0, state.y + (try signed(&r, 3))))
                state.z = min(15, max(-15, state.z + (try signed(&r, 3))))
            } else {
                state.x = try r.read(6); state.y = try r.read(6)
                let sign = try r.flag() ? 1 : -1
                state.z = try r.read(4) * sign
            }
            state.position()
            if try r.flag() {
                state.properties.distance = try r.flag() ? nil : [1.1,1.3,1.6,2,2.5,3.2,4,5,6.3,7.9,10,12.6,15.8,20,25.1,50.1][r.read(4)]
            } else { state.properties.distance = 1 }
        }
        if mask & 4 != 0 {
            state.properties.zones = try r.read(3)
            guard state.properties.zones < 6 else { throw SpecError.unsupported("reserved OAMD zone") }
            state.properties.elevation = try r.flag()
        }
        if mask & 2 != 0 {
            switch try r.read(2) {
            case 0: state.properties.width = 0; state.properties.depth = 0; state.properties.height = 0
            case 1:
                let size = try Double(r.read(5)) / 31
                state.properties.width = size; state.properties.depth = size; state.properties.height = size
            case 2:
                state.properties.width = try Double(r.read(5)) / 31
                state.properties.depth = try Double(r.read(5)) / 31
                state.properties.height = try Double(r.read(5)) / 31
            default: throw SpecError.unsupported("reserved OAMD size")
            }
        }
        if mask & 1 != 0 {
            state.properties.screen = try r.flag()
            if state.properties.screen {
                state.properties.screenFactor = try Double(r.read(3) + 1) / 8
                state.properties.depthFactor = try [0.25,0.5,1,2][r.read(2)]
            } else { state.properties.screenFactor = 0; state.properties.depthFactor = 1 }
        }
        state.properties.snap = try r.flag()
    }

    private static func extended(_ body: BitReader, coded: inout [[Coded]], previous: [Coded], identities: [OAMDIdentity]) throws -> Bool {
        var r = body
        var requiresPreviousDivergence = false
        if try r.flag() {
            for object in coded.indices {
                for block in coded[object].indices {
                    var divergence = 0.0
                    if coded[object][block].properties.active && identities[object].isDynamic, try r.flag() {
                        switch try r.read(2) {
                        case 0: divergence = try [0.500755,0.608529,0.704833,1][r.read(2)]
                        case 1:
                            if block == 0 { requiresPreviousDivergence = true }
                            divergence = (block == 0 ? previous[object] : coded[object][block - 1]).properties.divergence
                        case 2:
                            let code = try r.read(6)
                            guard code > 0 else { throw SpecError.unsupported("reserved divergence code") }
                            divergence = divergenceValues[code - 1]
                        default: throw SpecError.unsupported("reserved divergence mode")
                        }
                    }
                    coded[object][block].properties.divergence = divergence
                }
            }
        } else {
            for object in coded.indices { for block in coded[object].indices { coded[object][block].properties.divergence = 0 } }
        }
        if try r.flag() {
            for object in coded.indices {
                for block in coded[object].indices {
                    var precision = [0,0,0]
                    if coded[object][block].properties.active && identities[object].isDynamic, try r.flag() {
                        let mask = try r.read(3)
                        for axis in 0..<3 where mask & (4 >> axis) != 0 { precision[axis] = try [1,2,-1,-2][r.read(2)] }
                    }
                    coded[object][block].position(precision)
                }
            }
        }
        try padding(&r)
        return requiresPreviousDivergence
    }

    private static let divergenceValues: [Double] = [
        0,0.004026,0.007160,0.012731,0.020173,0.028485,0.040210,0.050582,0.063601,0.079914,0.100299,
        0.125666,0.140532,0.157027,0.175282,0.195417,0.217536,0.241718,0.268002,0.296377,0.326766,
        0.359017,0.392895,0.428081,0.464184,0.500755,0.537316,0.573389,0.608529,0.642346,0.674524,
        0.704833,0.733123,0.759320,0.783416,0.805451,0.825506,0.843686,0.860112,0.874914,0.888222,
        0.900168,0.910875,0.920461,0.929035,0.936698,0.943544,0.949656,0.955112,0.959980,0.964322,
        0.968195,0.974729,0.979923,0.984050,0.987330,0.989935,0.992874,0.994955,0.996817,0.998210,0.998993,1
    ]

    private static func trim(_ body: BitReader, objects: Int, sample: Int64, policy: TrimPolicy) throws -> OAMDTrim {
        var r = body, trim = OAMDTrim()
        var raw = body
        let bitCount = raw.remaining
        var packedBody = Data(repeating: 0, count: (bitCount + 7) / 8)
        for bit in 0..<bitCount {
            packedBody[bit / 8] |= UInt8(try raw.read(1)) << (7 - bit % 8)
        }
        trim.originalElementBody = packedBody
        trim.originalElementBodyBitCount = bitCount
        trim.warp = try r.read(2)
        if trim.warp >= 2 {
            let reason = "reserved trim warp code \(trim.warp) at sample \(sample) (TS 103 420 Table 32 reserves 2 and 3)"
            guard policy == .monitorPreserveReservedWarp else { throw SpecError.unsupported(reason) }
            // Unknown warp may imply unknown subsequent semantics. Preserve
            // the entire declared body without guessing an alternative syntax.
            var raw = body
            let count = raw.remaining
            var packed = Data(repeating: 0, count: (count + 7) / 8)
            for bit in 0..<count { packed[bit / 8] |= UInt8(try raw.read(1)) << (7 - bit % 8) }
            trim.mode = nil
            // The update already carries its sample timestamp. Keep equal
            // opaque bodies equal across frames, so only state changes persist.
            let stableReason = "reserved trim warp code \(trim.warp) (TS 103 420 Table 32 reserves 2 and 3)"
            trim.uninterpretedElement = .init(body: packed, bitCount: count, reason: stableReason)
            return trim
        }
        try r.skip(2)
        let mode = try r.read(2)
        trim.mode = mode
        guard mode < 3 else { throw SpecError.unsupported("reserved global trim mode") }
        if mode == 2 {
            for _ in 0..<9 {
                var config = OAMDTrim.Configuration()
                if try !r.flag() {
                    config.defaultTrim = false
                    config.disabled = try r.flag()
                    if !config.disabled {
                        // trim_balance_presence[] is transmitted in array
                        // index order, 0 first. It is not a five-bit unsigned
                        // integer: treating the first flag as bit 4 swaps
                        // surround/height fields with five-bit balance fields.
                        var mask = 0
                        for index in 0..<5 {
                            if try r.flag() { mask |= 1 << index }
                        }
                        if mask & 16 != 0 { config.centre = try r.read(4) }
                        if mask & 8 != 0 {
                            let code = try r.read(4)
                            guard code >= 4 else { throw SpecError.unsupported("reserved trim_surround code \(code)") }
                            config.surround = code
                        }
                        if mask & 4 != 0 {
                            let code = try r.read(4)
                            guard code >= 4 else { throw SpecError.unsupported("reserved trim_height code \(code)") }
                            config.height = code
                        }
                        if mask & 2 != 0 { let sign = try r.flag() ? 1 : -1; config.topBottomBalance = try (r.read(4) + 1) * sign }
                        if mask & 1 != 0 { let sign = try r.flag() ? 1 : -1; config.listenerBalance = try (r.read(4) + 1) * sign }
                    }
                }
                trim.configurations.append(config)
            }
        }
        let perObject = try r.flag()
        for _ in 0..<objects { trim.disabledObjects.append(perObject ? try r.flag() : false) }
        try padding(&r)
        return trim
    }

    private static func padding(_ r: inout BitReader) throws {
        while r.remaining > 0 { guard try r.read(min(32, r.remaining)) == 0 else { throw SpecError.invalid("nonzero OAMD element padding") } }
    }
}

/// Sample-addressed evaluator; binary search also supports random seeks.
/// A new ramp begins at the evaluated position of the preceding ramp, not its
/// unrealized target. This prevents jumps when updates overlap in time.
struct OAMDTimeline {
    struct Segment { let update: OAMDUpdate; let from: OAMDProperties }
    private(set) var segments: [Segment]

    init(updates: [OAMDUpdate]) throws {
        segments = []
        try append(updates)
    }

    mutating func append(_ updates: [OAMDUpdate]) throws {
        for update in updates {
            guard update.sample >= 0, update.rampSamples >= 0,
                  segments.last.map({ update.sample > $0.update.sample }) ?? true else { throw SpecError.invalid("OAMD timeline ordering") }
            let from = segments.last.map { Self.evaluate($0, sample: update.sample) } ?? OAMDProperties()
            segments.append(Segment(update: update, from: from))
        }
    }

    func properties(at sample: Int64) -> OAMDProperties {
        var low = 0, high = segments.count
        while low < high { let middle = (low + high) / 2; if segments[middle].update.sample <= sample { low = middle + 1 } else { high = middle } }
        return low == 0 ? OAMDProperties() : Self.evaluate(segments[low - 1], sample: sample)
    }

    /// Gain-only monotonic sampling avoids a position/property binary search
    /// for every PCM sample. Segment boundaries and interrupted ramps are exact.
    func gains(at origin: Int64, count: Int) -> [Double] {
        var low = 0, high = segments.count
        while low < high { let mid = (low + high) / 2; if segments[mid].update.sample <= origin { low = mid + 1 } else { high = mid } }
        var index = low - 1
        return (0..<count).map { offset in
            let sample = origin + Int64(offset)
            while index + 1 < segments.count, segments[index + 1].update.sample <= sample { index += 1 }
            guard index >= 0 else { return 0 }
            let segment = segments[index], update = segment.update
            guard update.rampSamples > 0 else { return update.target.gain }
            let t = min(1, max(0, Double(sample - update.sample) / Double(update.rampSamples)))
            return segment.from.gain + (update.target.gain - segment.from.gain) * t
        }
    }

    private static func evaluate(_ segment: Segment, sample: Int64) -> OAMDProperties {
        let update = segment.update
        if update.rampSamples == 0 { return update.target }
        return update.target.interpolated(from: segment.from, fraction: Double(sample - update.sample) / Double(update.rampSamples))
    }
}
