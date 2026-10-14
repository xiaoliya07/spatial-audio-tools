import Foundation

extension RASpeakerLayout {
    var playbackLayout: RenderLayout {
        RenderLayout(name: "CICP \(cicp) · \(title)", channels: channelLabels.count,
                     channelOrder: playbackNames.joined(separator: ", "), hasStandardWaveMask: false)
    }

    var playbackNames: [String] {
        channelLabels.map { label in
            if label.hasPrefix("LFE") { return label }
            if label.hasSuffix("L") || label.contains("FL") || label.contains("BL") || label.hasPrefix("SiL") { return "L_" + label }
            if label.hasSuffix("R") || label.contains("FR") || label.contains("BR") || label.hasPrefix("SiR") { return "R_" + label }
            return "C_" + label
        }
    }

    // Exact azimuth/elevation pairs from libmpegh's CICP geometry ROM, reordered
    // only for the existing user-facing 22.2 channel order. Not object metadata.
    var speakerPositions: [ADMObjectPosition] {
        let coordinates = Self.geometry[cicp] ?? []
        return channelLabels.enumerated().compactMap { index, name in
            guard !name.hasPrefix("LFE"), coordinates.indices.contains(index) else { return nil }
            let azimuth = coordinates[index].x * .pi / 180
            let elevation = coordinates[index].y * .pi / 180
            return ADMObjectPosition(id: "CICP\(cicp).\(index)", name: name,
                x: -sin(azimuth) * cos(elevation) * 0.92,
                y: cos(azimuth) * cos(elevation) * 0.92,
                z: 0.2 + sin(elevation) * 0.72, ordinal: index + 1)
        }
    }

    private static let geometry: [Int: [SIMD2<Double>]] = [
        1: [.init(0, 0)],
        2: [.init(30, 0), .init(-30, 0)],
        3: [.init(30, 0), .init(-30, 0), .init(0, 0)],
        4: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(180, 0)],
        5: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(110, 0), .init(-110, 0)],
        6: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(110, 0), .init(-110, 0)],
        7: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(110, 0), .init(-110, 0), .init(60, 0), .init(-60, 0)],
        9: [.init(30, 0), .init(-30, 0), .init(180, 0)],
        10: [.init(30, 0), .init(-30, 0), .init(110, 0), .init(-110, 0)],
        11: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(110, 0), .init(-110, 0), .init(180, 0)],
        12: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(110, 0), .init(-110, 0), .init(135, 0), .init(-135, 0)],
        13: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(45, -15), .init(135, 0), .init(-135, 0), .init(60, 0), .init(-60, 0), .init(180, 0), .init(-45, -15), .init(90, 0), .init(-90, 0), .init(45, 35), .init(-45, 35), .init(0, 35), .init(0, 90), .init(135, 35), .init(-135, 35), .init(90, 35), .init(-90, 35), .init(180, 35), .init(0, -15), .init(45, -15), .init(-45, -15)],
        14: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(110, 0), .init(-110, 0), .init(30, 35), .init(-30, 35)],
        15: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(45, -15), .init(135, 0), .init(-135, 0), .init(-45, -15), .init(90, 0), .init(-90, 0), .init(45, 35), .init(-45, 35), .init(180, 35)],
        16: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(110, 0), .init(-110, 0), .init(30, 35), .init(-30, 35), .init(110, 35), .init(-110, 35)],
        17: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(110, 0), .init(-110, 0), .init(30, 35), .init(-30, 35), .init(0, 35), .init(110, 35), .init(-110, 35), .init(0, 90)],
        18: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(110, 0), .init(-110, 0), .init(150, 0), .init(-150, 0), .init(30, 35), .init(-30, 35), .init(0, 35), .init(110, 35), .init(-110, 35), .init(0, 90)],
        19: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(135, 0), .init(-135, 0), .init(90, 0), .init(-90, 0), .init(30, 35), .init(-30, 35), .init(135, 35), .init(-135, 35)],
        20: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(135, 0), .init(-135, 0), .init(90, 0), .init(-90, 0), .init(45, 35), .init(-45, 35), .init(135, 35), .init(-135, 35), .init(60, 0), .init(-60, 0)],
    ]
}
