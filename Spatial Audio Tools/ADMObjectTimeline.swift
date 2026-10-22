import Foundation

struct ADMObjectPosition: Identifiable, Equatable, Sendable {
    static let lfeID = "ADMMonitor.LFE"
    let id: String
    let name: String
    /// ADM coordinates: X right, Y front, Z up. No speaker-grid scaling.
    let x: Double
    let y: Double
    let z: Double
    var level: Float = 1
    /// Unsmoothed, control-adjusted PCM peak and its smoothly gated visibility.
    /// Keeping these separate makes silent Renderer objects grey during release.
    var signalLevel: Float?
    var visibility: Float?
    var ordinal: Int = 0
    var bedMuted = false
    /// Speaker matrices can span the full room, including below the listener
    /// in Person style. Atmos objects retain their existing upper-half mapping.
    var roomHeightIsAbsolute = false

    var matchesSpeakerBed: Bool {
        Self.bedCoordinates.contains {
            abs(x - $0.x) < 0.0001 && abs(y - $0.y) < 0.0001 && abs(z - $0.z) < 0.0001
        }
    }

    // ADM uses normalized coordinates; speaker positions use -100...100.
    private static let bedCoordinates: [SIMD3<Double>] = [
        .init(-1, 1, 0), .init(1, 1, 0), .init(0, 1, 0),
        .init(-1, 0, 0), .init(1, 0, 0), .init(-1, -1, 0), .init(1, -1, 0),
        .init(-1, 0.68, 0), .init(1, 0.68, 0),
        .init(-1, 1, 1), .init(1, 1, 1), .init(-1, 0, 1), .init(1, 0, 1),
        .init(-1, -1, 1), .init(1, -1, 1)
    ]

    static func speakerAbbreviation(_ name: String) -> String {
        let short = name.hasPrefix("RC_") ? String(name.dropFirst(3)) : name
        let aliases = ["RoomCentricLeft": "L", "RoomCentricRight": "R", "RoomCentricCenter": "C",
                       "RoomCentricLeftSurround": "Ls", "RoomCentricRightSurround": "Rs",
                       "RoomCentricLeftSideSurround": "Ls", "RoomCentricRightSideSurround": "Rs",
                       "RoomCentricLeftRearSurround": "Lrs", "RoomCentricRightRearSurround": "Rrs",
                       "RoomCentricLeftTopSurround": "Ltm", "RoomCentricRightTopSurround": "Rtm",
                       "FrontLeft": "L", "FrontRight": "R", "FrontCenter": "C", "ScreenLFE": "LFE",
                       "SideLeft": "Ls", "SideRight": "Rs", "RearLeft": "Lrs", "RearRight": "Rrs",
                       "TopFrontLeft": "Ltf", "TopFrontRight": "Rtf", "TopSideLeft": "Ltm", "TopSideRight": "Rtm",
                       "TopRearLeft": "Ltr", "TopRearRight": "Rtr", "WideLeft": "Lw", "WideRight": "Rw",
                       "Lss": "Ls", "Rss": "Rs", "Lts": "Ltm", "Rts": "Rtm"]
        return aliases[short] ?? short
    }

    static func orderedBedChannels(_ channels: [Self]) -> [Self] {
        let order = ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs", "Lw", "Rw",
                     "Ltf", "Rtf", "Ltm", "Rtm", "Ltr", "Rtr"]
        return channels.enumerated().sorted { a, b in
            let left = order.firstIndex(of: a.element.name) ?? order.count
            let right = order.firstIndex(of: b.element.name) ?? order.count
            return left == right ? a.offset < b.offset : left < right
        }.map(\.element)
    }
}

struct ADMObjectBlock: Sendable {
    let start: Double
    var duration: Double
    let interpolation: Double
    let x: Double
    let y: Double
    let z: Double
}

struct ADMObjectTrack: Sendable {
    let id: String
    let name: String
    var blocks: [ADMObjectBlock]

    func position(at time: Double) -> ADMObjectPosition? {
        // Binary search also handles reverse seeking without retaining a cursor.
        var low = 0, high = blocks.count
        while low < high {
            let mid = (low + high) / 2
            if blocks[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        let index = low - 1, block = blocks[index]
        guard time < block.start + block.duration + 0.00002 else { return nil }
        let previous = index > 0 ? blocks[index - 1] : block
        let mix = block.interpolation > 0 ? min(1, max(0, (time - block.start) / block.interpolation)) : 1
        return ADMObjectPosition(id: id, name: name,
            x: previous.x + (block.x - previous.x) * mix,
            y: previous.y + (block.y - previous.y) * mix,
            z: previous.z + (block.z - previous.z) * mix)
    }
}

struct ADMObjectTimeline: Sendable {
    var tracks: [ADMObjectTrack]
    var availableUntil: Double

    static func read(xml url: URL) throws -> Self {
        guard let stream = InputStream(url: url) else { throw CocoaError(.fileReadUnknown) }
        return try read(parser: XMLParser(stream: stream))
    }

    static func read(data: Data, includingSpeakers: Bool = false) throws -> Self {
        try read(parser: XMLParser(data: data), includingSpeakers: includingSpeakers)
    }

    private static func read(parser: XMLParser, includingSpeakers: Bool = false) throws -> Self {
        let delegate = ADMXMLReader()
        delegate.includingSpeakers = includingSpeakers
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), delegate.failure == nil else {
            throw delegate.failure ?? parser.parserError ?? CocoaError(.fileReadCorruptFile)
        }
        return Self(tracks: delegate.tracks, availableUntil: delegate.availableUntil)
    }
}

private final class ADMXMLReader: NSObject, XMLParserDelegate {
    var includingSpeakers = false
    var tracks: [ADMObjectTrack] = []
    var availableUntil = 0.0
    var failure: Error?
    private var trackID: String?
    private var trackName = ""
    private var blocks: [ADMObjectBlock] = []
    private var inBlock = false
    private var start = 0.0, duration = Double.infinity, interpolation = Double.infinity
    private var coordinates: [String: Double] = [:]
    private var coordinate: String?
    private var text = ""
    private var jumpLength = 0.0

    static func time(_ value: String) -> Double? {
        let fields = value.split(separator: ":")
        if fields.count == 3, let h = Double(fields[0]), let m = Double(fields[1]) {
            let tail = String(fields[2])
            if let dot = tail.firstIndex(of: "."), tail.contains("S") {
                let fraction = tail[tail.index(after: dot)...].split(separator: "S")
                guard fraction.count == 2, let n = Double(fraction[0]), let d = Double(fraction[1]), d > 0,
                      let s = Double(tail[..<dot]) else { return nil }
                return h * 3600 + m * 60 + s + n / d
            }
            guard let s = Double(tail) else { return nil }
            return h * 3600 + m * 60 + s
        }
        return Double(value)
    }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        text = ""
        switch element {
        case "audioFormatExtended":
            if let value = attributes["availableUntil"], let time = Self.time(value) { availableUntil = time }
        case "audioProgramme":
            if let value = attributes["end"], let time = Self.time(value) { availableUntil = max(availableUntil, time) }
        case "audioChannelFormat":
            let kind = attributes["typeDefinition"] ?? attributes["typeString"] ?? ""
            trackID = kind == "Objects" || attributes["typeLabel"] == "0003" ||
                (includingSpeakers && (kind == "DirectSpeakers" || attributes["typeLabel"] == "0001"))
                ? attributes["audioChannelFormatID"] : nil
            trackName = attributes["audioChannelFormatName"] ?? trackID ?? ""
            blocks = []
        case "audioBlockFormat" where trackID != nil:
            inBlock = true
            start = Self.time(attributes["rtime"] ?? attributes["offset"] ?? "0") ?? .nan
            duration = attributes["duration"].map { Self.time($0) ?? .nan } ?? .infinity
            interpolation = duration
            coordinates = [:]
        case "position" where inBlock:
            coordinate = attributes["coordinate"]
        case "jumpPosition" where inBlock:
            jumpLength = attributes["interpolationLength"].map { Self.time($0) ?? .nan } ?? 0
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch element {
        case "position" where inBlock:
            if let coordinate, let number = Double(value), number.isFinite { coordinates[coordinate] = number }
            coordinate = nil
        case "jumpPosition" where inBlock:
            if value == "1" { interpolation = jumpLength }
        case "audioBlockFormat" where inBlock:
            inBlock = false
            var x = coordinates["X"], y = coordinates["Y"], z = coordinates["Z"] ?? 0
            if x == nil || y == nil, let azimuth = coordinates["azimuth"] {
                let a = azimuth * .pi / 180, e = (coordinates["elevation"] ?? 0) * .pi / 180
                let d = coordinates["distance"] ?? 1
                x = -sin(a) * cos(e) * d; y = cos(a) * cos(e) * d; z = sin(e) * d
            }
            guard let x, let y, start.isFinite, start >= 0, duration > 0,
                  interpolation >= 0, x.isFinite, y.isFinite, z.isFinite else {
                failure = NSError(domain: "ADM", code: 1, userInfo: [NSLocalizedDescriptionKey: "ADM 对象包含无效的位置或时间。"])
                parser.abortParsing(); return
            }
            guard blocks.last.map({ $0.start <= start }) ?? true else {
                failure = CocoaError(.fileReadCorruptFile); parser.abortParsing(); return
            }
            blocks.append(ADMObjectBlock(start: start, duration: duration, interpolation: interpolation, x: x, y: y, z: z))
            if duration.isFinite { availableUntil = max(availableUntil, start + duration) }
        case "audioChannelFormat":
            if let trackID, !blocks.isEmpty { tracks.append(.init(id: trackID, name: trackName, blocks: blocks)) }
            trackID = nil; blocks = []
        default: break
        }
        text = ""
    }
}
