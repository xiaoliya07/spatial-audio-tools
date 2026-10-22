import Foundation

/// The decoder's interleaved order, derived from the source channel layout.
/// This is independent of the selectable Atmos rendering target.
struct ChannelAudioInfo: Sendable, Equatable {
    let sampleRate: Int
    let channels: Int
    let sourceLayout: String?

    var names: [String] {
        if channels == 2 { return ["L", "R"] }
        let description = sourceLayout ?? ""
        var order = Self.layouts[description] ?? description
        if let start = order.firstIndex(of: "("), order.hasSuffix(")"), order.contains(" channels (") {
            order = String(order[order.index(after: start)..<order.index(before: order.endIndex)])
        }
        let labels = order.split(separator: "+").map(String.init)
        guard labels.count == channels else {
            return (1...channels).map { "Ch\($0)" }
        }
        return labels.enumerated().map { Self.labels[$0.element] ?? "Ch\($0.offset + 1)" }
    }

    var layout: RenderLayout {
        let title = channels == 2 ? "2.0" : (sourceLayout ?? "\(channels) 声道（未标记）")
        return RenderLayout(name: title, channels: channels, channelOrder: names.joined(separator: ", "), hasStandardWaveMask: false)
    }

    private static let labels: [String: String] = [
        "FL": "L", "FR": "R", "FC": "C", "LFE": "LFE", "BL": "Lrs", "BR": "Rrs",
        "SL": "Ls", "SR": "Rs", "BC": "Cs", "FLC": "Lc", "FRC": "Rc",
        "TC": "Ts", "TFL": "Ltf", "TFR": "Rtf", "TFC": "Ctf", "TBL": "Ltr", "TBR": "Rtr", "TBC": "Ctr",
        "DL": "Ldm", "DR": "Rdm", "WL": "Lw", "WR": "Rw", "SDL": "Lsd", "SDR": "Rsd", "LFE2": "LFE2",
        "TSL": "Ltm", "TSR": "Rtm", "BFC": "Cbf", "BFL": "Lbf", "BFR": "Rbf",
        "SSL": "Lss", "SSR": "Rss", "TTL": "Lts", "TTR": "Rts", "BIL": "L", "BIR": "R"
    ]

    // Standard decompositions from the bundled FFmpeg's `-layouts`. WAV masks,
    // FLAC and AAC all decode to this order; do not substitute Atmos's order.
    private static let layouts: [String: String] = [
        "mono": "FC", "stereo": "FL+FR", "2.1": "FL+FR+LFE", "3.0": "FL+FR+FC", "3.0(back)": "FL+FR+BC",
        "4.0": "FL+FR+FC+BC", "quad": "FL+FR+BL+BR", "quad(side)": "FL+FR+SL+SR", "3.1": "FL+FR+FC+LFE",
        "5.0": "FL+FR+FC+BL+BR", "5.0(side)": "FL+FR+FC+SL+SR", "4.1": "FL+FR+FC+LFE+BC",
        "5.1": "FL+FR+FC+LFE+BL+BR", "5.1(side)": "FL+FR+FC+LFE+SL+SR",
        "6.0": "FL+FR+FC+BC+SL+SR", "6.0(front)": "FL+FR+FLC+FRC+SL+SR", "3.1.2": "FL+FR+FC+LFE+TFL+TFR",
        "hexagonal": "FL+FR+FC+BL+BR+BC", "6.1": "FL+FR+FC+LFE+BC+SL+SR", "6.1(back)": "FL+FR+FC+LFE+BL+BR+BC",
        "6.1(front)": "FL+FR+LFE+FLC+FRC+SL+SR", "7.0": "FL+FR+FC+BL+BR+SL+SR", "7.0(front)": "FL+FR+FC+FLC+FRC+SL+SR",
        "7.1": "FL+FR+FC+LFE+BL+BR+SL+SR", "7.1(wide)": "FL+FR+FC+LFE+BL+BR+FLC+FRC",
        "7.1(wide-side)": "FL+FR+FC+LFE+FLC+FRC+SL+SR", "5.1.2": "FL+FR+FC+LFE+SL+SR+TFL+TFR",
        "5.1.2(back)": "FL+FR+FC+LFE+BL+BR+TFL+TFR", "octagonal": "FL+FR+FC+BL+BR+BC+SL+SR",
        "cube": "FL+FR+BL+BR+TFL+TFR+TBL+TBR", "5.1.4": "FL+FR+FC+LFE+SL+SR+TFL+TFR+TBL+TBR",
        "7.1.2": "FL+FR+FC+LFE+BL+BR+SL+SR+TFL+TFR", "7.1.4": "FL+FR+FC+LFE+BL+BR+SL+SR+TFL+TFR+TBL+TBR",
        "7.2.3": "FL+FR+FC+LFE+BL+BR+SL+SR+TFL+TFR+TBC+LFE2",
        "9.1.4": "FL+FR+FC+LFE+BL+BR+FLC+FRC+SL+SR+TFL+TFR+TBL+TBR",
        "9.1.6": "FL+FR+FC+LFE+BL+BR+FLC+FRC+SL+SR+TFL+TFR+TBL+TBR+TSL+TSR",
        "hexadecagonal": "FL+FR+FC+BL+BR+BC+SL+SR+TFL+TFC+TFR+TBL+TBC+TBR+WL+WR",
        "binaural": "BIL+BIR", "downmix": "DL+DR",
        "22.2": "FL+FR+FC+LFE+BL+BR+FLC+FRC+BC+SL+SR+TC+TFL+TFC+TFR+TBL+TBC+TBR+LFE2+TSL+TSR+BFC+BFL+BFR"
    ]
}
