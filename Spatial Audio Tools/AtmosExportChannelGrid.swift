import SwiftUI

private struct ExportChannelFrames: PreferenceKey {
  static let defaultValue: [String: CGRect] = [:]
  static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
    value.merge(nextValue(), uniquingKeysWith: { _, new in new })
  }
}

/// Export controls follow the room's left/right and front/rear speaker positions.
struct AtmosExportChannelGrid: View {
  @ObservedObject var model: ConversionModel
  private static let channelDisplayNames = [
    "LFE1": "LFE", "BL": "Ls", "BR": "Rs", "BLc": "Lrs", "BRc": "Rrs",
    "TpFL": "Ltf", "TpFR": "Rtf", "TpSiL": "Ltm", "TpSiR": "Rtm",
    "TpBL": "Ltr", "TpBR": "Rtr"
  ]

  var body: some View {
    SpeakerExportChannelGrid(pairs: model.layout.exportChannelPairs,
                             disabled: model.isBusy || model.canCancelRender,
                             isSelected: model.monoChannelSelected,
                             setSelected: { model.setMonoChannel($0, selected: $1) },
                             displayName: { Self.channelDisplayNames[$0] ?? $0 })
  }
}

enum ExportChannelGridTemplate {
  case atmos, mpegH, mpegH22Point2, audioVivid
}

struct SpeakerExportChannelGrid: View {
  let pairs: [[String]]
  let disabled: Bool
  let isSelected: (String) -> Bool
  let setSelected: (String, Bool) -> Void
  var displayName: (String) -> String = { $0 }
  var template: ExportChannelGridTemplate = .atmos
  var layoutCICP: Int? = nil
  @State private var frames: [String: CGRect] = [:]
  @State private var selectionDrag = ExportSelectionDrag()
  @GestureState private var dragging = false
  @Namespace private var coordinateSpace

  var body: some View {
    Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 6) {
      GridRow {
        if template == .mpegH22Point2 {
          Text("地面层").frame(height: 24).gridCellColumns(3).gridCellAnchor(.leading)
          layerSpacing
        }
        Text("人耳层").frame(height: 24).gridCellColumns(3).gridCellAnchor(.leading)
        layerSpacing
        Text("空中层").frame(height: 24).gridCellColumns(template == .audioVivid ? 2 : 3).gridCellAnchor(.leading)
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      let rows = atmosRows
      ForEach(rows.indices, id: \.self) { rowIndex in
        GridRow {
          ForEach(rows[rowIndex].indices, id: \.self) { column in
            if let channel = rows[rowIndex][column] {
              channelToggle(channel)
            } else {
              Color.clear.frame(width: 60, height: 24)
            }
            if column == 2 || (template == .mpegH22Point2 && column == 5) {
              layerSpacing
            }
          }
        }
      }
    }
    .overlay {
      GeometryReader { geometry in
        Path { path in
          // Center each line in a dedicated 24pt spacer, with 6pt gaps
          // on both sides so channel controls stay clear of the divider.
          let boundaries: [CGFloat] = template == .mpegH22Point2 ? [210, 438] : [210]
          for x in boundaries {
            path.move(to: CGPoint(x: x, y: 8))
            path.addLine(to: CGPoint(x: x, y: max(8, geometry.size.height - 8)))
          }
        }
        .stroke(Color.primary.opacity(0.15), lineWidth: 1)
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
    .toggleStyle(.checkbox)
    .coordinateSpace(name: coordinateSpace)
    .onPreferenceChange(ExportChannelFrames.self) { frames = $0 }
    .onChange(of: dragging) { _, active in
      if !active { selectionDrag = ExportSelectionDrag() }
    }
    .onChange(of: pairs) { _, _ in selectionDrag = ExportSelectionDrag() }
    .onDisappear { selectionDrag = ExportSelectionDrag() }
    .frame(maxWidth: .infinity, alignment: .leading)
    .help("按住并拖过声道可连续选择或取消选择")
  }

  private var layerSpacing: some View {
    Color.clear.frame(width: 24, height: 24)
  }

  private func layeredChannel(matching candidates: [String]) -> String? {
    let available = pairs.flatMap { $0 }
    for candidate in candidates {
      if let channel = available.first(where: { $0 == candidate }) {
        return channel
      }
    }
    return available.first { candidates.contains(displayName($0)) }
  }

  // Each format owns a template. Switching layouts within that format only
  // hides missing channels and never fills their slots with other channels.
  private var atmosRows: [[String?]] {
    var slots: [[[String]]]
    switch template {
    case .atmos:
      slots = [
      [["L", "FL"], ["C", "FC"], ["R", "FR"], ["Ltf", "TpFL", "TFL"], ["TpFC"], ["Rtf", "TpFR", "TFR"]],
      [["Lw"], ["LFE", "LFE1"], ["Rw"], [], ["TpC"], []],
      [["Ls", "BL"], [], ["Rs", "BR"], ["Ltm", "TpSiL"], [], ["Rtm", "TpSiR"]],
      [["Lrs", "BLc"], [], ["Rrs", "BRc"], ["Ltr", "TpBL", "TBL"], ["TpBC"], ["Rtr", "TpBR", "TBR"]],
      [["FLc"], ["BC"], ["FRc"], ["TpFLc"], [], ["TpFRc"]],
      [["SiL"], ["LFE2"], ["SiR"], ["TpBLc"], [], ["TpBRc"]],
      [["SiL_screen"], ["LFE3"], ["SiR_screen"], [], [], []],
      [["BtFL"], ["BtFC"], ["BtFR"], [], [], []]
    ]
    case .mpegH:
      slots = [
        [["FL"], ["FC"], ["FR"], ["TpFL", "TpFLc"], ["TpFC"], ["TpFR", "TpFRc"]],
        [["FLc", "SiL_screen"], ["LFE1"], ["FRc", "SiR_screen"], [], [], []],
        [["BL", "SiL"], [], ["BR", "SiR"], ["TpSiL"], [], ["TpSiR"]],
        [["BLc"], ["BC"], ["BRc"], ["TpBL", "TpBLc"], ["TpC", "TpBC"], ["TpBR", "TpBRc"]],
        [[], ["LFE3"], [], [], [], []]
      ]
    case .mpegH22Point2:
      slots = [
        [["BtFL"], ["BtFC"], ["BtFR"], ["FL"], ["FC"], ["FR"], ["TpFL"], ["TpFC"], ["TpFR"]],
        [["LFE1"], [], ["LFE2"], ["FLc"], [], ["FRc"], [], [], []],
        [[], ["LFE3"], [], ["BL"], [], ["BR"], ["TpSiL"], ["TpC"], ["TpSiR"]],
        [[], [], [], ["SiL"], ["BC"], ["SiR"], ["TpBL"], ["TpBC"], ["TpBR"]],
        [[], [], [], ["BLc"], [], ["BRc"], ["TpBLc"], [], ["TpBRc"]],
        [[], [], [], ["SiL_screen"], [], ["SiR_screen"], [], [], []]
      ]
    case .audioVivid:
      slots = [
        [["L"], ["C"], ["R"], ["Ltf"], [], ["Rtf"]],
        [["Ls"], ["LFE"], ["Rs"], ["Ltm"], [], ["Rtm"]],
        [["Lrs"], [], ["Rrs"], ["Ltr"], [], ["Rtr"]]
      ]
    }
    if template == .mpegH, let layoutCICP {
      if [5, 6, 7, 10, 11, 14, 16, 17].contains(layoutCICP) {
        slots[2][0] = ["SiL"]
        slots[2][2] = ["SiR"]
        slots[3][0] = ["BL", "BLc"]
        slots[3][2] = ["BR", "BRc"]
      }
      if layoutCICP == 15 {
        slots[1][0] = []
        slots[1][1] = ["LFE2"]
        slots[1][2] = []
        slots[2][1] = ["LFE3"]
        slots[4][1] = []
      }
    }
    var rows = slots.map { row in row.map { layeredChannel(matching: $0) } }
    if template == .audioVivid {
      rows = rows.map { row in Array(row.prefix(3)) + [row[3], row[5]] }
    }
    // Front-center pairs exchange visual slots with the front speakers only
    // when both channels are present; channel identity stays unchanged.
    func position(matching names: [String]) -> (row: Int, column: Int)? {
      for row in rows.indices {
        for column in rows[row].indices {
          if let channel = rows[row][column],
             names.contains(channel) || names.contains(displayName(channel)) {
            return (row, column)
          }
        }
      }
      return nil
    }
    for (front, frontCenter) in [(["FL", "L"], ["FLc"]), (["FR", "R"], ["FRc", "RLc"])] {
      if let a = position(matching: front), let b = position(matching: frontCenter) {
        let channel = rows[a.row][a.column]
        rows[a.row][a.column] = rows[b.row][b.column]
        rows[b.row][b.column] = channel
      }
    }
    // Extra rows extend downward without moving the standard channel slots.
    while rows.count > (template == .audioVivid ? 3 : 4), rows.last?.allSatisfy({ $0 == nil }) == true {
      rows.removeLast()
    }
    return rows
  }

  private func channelToggle(_ channel: String) -> some View {
    Toggle(
      displayName(channel),
      isOn: Binding(
        get: { isSelected(channel) },
        set: { setSelected(channel, $0) })
    )
    .frame(width: 60, height: 24, alignment: .leading)
    .protectsWorkspaceLogoPattern()
    .contentShape(Rectangle())
    .help("将 \(channelDescription(channel)) 声道单独导出为单声道 WAV；按住拖动可多选")
    .accessibilityLabel("\(channelDescription(channel)) 单声道 WAV")
    .background(GeometryReader { geometry in
      Color.clear.preference(
        key: ExportChannelFrames.self,
        value: [channel: geometry.frame(in: .named(coordinateSpace))])
    })
    .highPriorityGesture(
      DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpace))
        .updating($dragging) { _, active, _ in active = true }
        .onChanged { value in
          guard !disabled else { return }
          if selectionDrag.selected == nil {
            selectionDrag.begin(at: value.startLocation, selected: !isSelected(channel))
          }
          paintSelection(to: value.location)
        }
        .onEnded { value in
          paintSelection(to: value.location)
          selectionDrag = ExportSelectionDrag()
        })
  }

  private func channelDescription(_ channel: String) -> String {
    switch channel {
    case "TpFC": return "\(displayName(channel))（高度前中置）"
    case "TpC": return "\(displayName(channel))（头顶正上方的顶中置）"
    case "TpBC": return "\(displayName(channel))（高度后中置）"
    default: return displayName(channel)
    }
  }

  private func paintSelection(to point: CGPoint) {
    guard !disabled, let selected = selectionDrag.selected else { return }
    for channel in selectionDrag.move(to: point, frames: frames) {
      setSelected(channel, selected)
    }
  }
}
