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

  var body: some View {
    SpeakerExportChannelGrid(pairs: model.layout.exportChannelPairs,
                             disabled: model.isBusy || model.canCancelRender,
                             isSelected: model.monoChannelSelected,
                             setSelected: { model.setMonoChannel($0, selected: $1) },
                             groundColumnCount: 3)
  }
}

struct SpeakerExportChannelGrid: View {
  let pairs: [[String]]
  let disabled: Bool
  let isSelected: (String) -> Bool
  let setSelected: (String, Bool) -> Void
  var displayName: (String) -> String = { $0 }
  var groundColumnCount = 2
  var sourceChannelOrder = false
  var fixedAtmosLayout = false
  var layered22Point2 = false
  @State private var frames: [String: CGRect] = [:]
  @State private var selectionDrag = ExportSelectionDrag()
  @GestureState private var dragging = false
  @Namespace private var coordinateSpace

  private var channelRows: [[String?]] {
    let heightNames: Set<String> = ["Ltf", "Rtf", "Ltm", "Rtm", "Ltr", "Rtr"]
    func isHeightPair(_ pair: [String]) -> Bool {
      pair.allSatisfy { heightNames.contains($0) || $0.hasPrefix("Tp") || $0.hasPrefix("Bt") }
    }
    func ordered(_ pairs: [[String]], by names: [String]) -> [[String]] {
      names.compactMap { name in pairs.first { $0.contains(name) } }
        + pairs.filter { pair in !pair.contains(where: names.contains) }
    }
    let ground = ordered(pairs.filter { !isHeightPair($0) }, by: ["L", "FL", "C", "FC", "Ls", "BL", "Lrs", "BLc", "Lw"])
    let height = ordered(pairs.filter(isHeightPair), by: ["Ltm", "Ltf", "Ltr"])
    return (0..<max(ground.count, height.count)).map { index in
      let left = index < ground.count ? ground[index] : []
      let right = index < height.count ? height[index] : []
      return [left.first, left.count > 1 ? left[1] : nil,
              right.first, right.count > 1 ? right[1] : nil]
    }
  }

  private var sourceRows: [[String?]] {
    let names = pairs.flatMap { $0 }
    return stride(from: 0, to: names.count, by: 4).map { start in
      (0..<4).map { offset in
        let index = start + offset
        return names.indices.contains(index) ? names[index] : nil
      }
    }
  }

  private func positionedRows(elevated: Bool) -> [Int: [String?]] {
    let names = pairs.flatMap { $0 }
    let matchingNames = names.filter { isElevated($0) == elevated }
    let rows = Dictionary(grouping: matchingNames) { spatialRow(for: $0) }
    return rows.mapValues { names in
      var row: [String?] = [nil, nil, nil]
      for name in names {
        let column = spatialColumn(for: name)
        if (0..<3).contains(column) {
          if row[column] == nil { row[column] = name }
          else if let openColumn = row.indices.first(where: { row[$0] == nil }) { row[openColumn] = name }
        }
      }
      return row
    }
  }

  private func isElevated(_ name: String) -> Bool {
    let canonical = displayName(name)
    return ["Ltf", "Rtf", "Ltm", "Rtm", "Ltr", "Rtr"].contains(canonical)
      || canonical.hasPrefix("Tp")
  }

  private func spatialColumn(for name: String) -> Int {
    let canonical = displayName(name)
    let center = ["C", "FC", "BC", "LFE", "LFE1", "LFE2", "TpFC", "TpC", "TpBC", "BtFC"]
    if center.contains(canonical) { return 1 }
    let right = ["R", "FR", "Rs", "Rrs", "Rw", "Rtf", "Rtm", "Rtr",
                 "BR", "BRc", "SiR", "SiR_screen", "TpFR", "TpBR", "TpSiR",
                 "TpFRc", "TpBRc", "BtFR"]
    return right.contains(canonical) || canonical.hasPrefix("R") ? 2 : 0
  }

  private func spatialRow(for name: String) -> Int {
    let canonical = displayName(name)
    switch canonical {
    case "L", "C", "R", "FL", "FR", "FC", "Ltf", "Rtf", "TpFL", "TpFR",
         "TpFLc", "TpFRc", "TpFC": return 3
    case "Lw", "Rw", "LFE", "LFE1", "LFE2": return 2
    case "Ls", "Rs", "BL", "BR", "SiL", "SiR", "Ltm", "Rtm", "TpSiL", "TpSiR": return 1
    case "Lrs", "Rrs", "BLc", "BRc", "Ltr", "Rtr", "TpBL", "TpBR",
         "TpBLc", "TpBRc", "TpBC": return 0
    default: return 1
    }
  }

  var body: some View {
    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
      if layered22Point2 {
        layered22Point2Grid
      } else {
        if sourceChannelOrder {
          GridRow {
            Text("源声道顺序").gridCellColumns(4)
          }
          .font(.caption)
          .foregroundStyle(.secondary)
        } else {
          GridRow {
            Text("地面声道").gridCellColumns(groundColumnCount)
            Text("空中声道").gridCellColumns(2)
          }
          .font(.caption)
          .foregroundStyle(.secondary)
        }
        ForEach(sourceChannelOrder ? sourceRows : (groundColumnCount == 3 || fixedAtmosLayout ? atmosRows : channelRows), id: \.self) { row in
          GridRow {
            ForEach(row.indices, id: \.self) { column in
              if let channel = row[column] {
                channelToggle(channel)
                  .padding(.trailing, !sourceChannelOrder && column == groundColumnCount - 1 ? 12 : 0)
              } else {
                Color.clear.frame(width: 52, height: 22)
                  .gridCellUnsizedAxes(.horizontal)
              }
            }
          }
        }
      }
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

  @ViewBuilder private var layered22Point2Grid: some View {
    HStack(alignment: .top, spacing: 24) {
      channelLayer("地面层", rows: [
        ["BtFL", "BtFC", "BtFR"],
        ["LFE1", nil, "LFE2"]
      ])
      channelLayer("人耳层", rows: [
        ["FL", "FC", "FR"],
        ["FLc", nil, "FRc"],
        ["BL", nil, "BR"],
        ["SiL", "BC", "SiR"]
      ])
      channelLayer("高度层", rows: [
        ["TpFL", "TpFC", "TpFR"],
        ["TpSiL", "TpC", "TpSiR"],
        ["TpBL", "TpBC", "TpBR"]
      ])
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private func channelLayer(_ title: String, rows: [[String?]]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title)
        .font(.callout.weight(.medium))
        .foregroundStyle(.secondary)
      Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
        ForEach(rows.indices, id: \.self) { rowIndex in
          GridRow {
            ForEach(rows[rowIndex].indices, id: \.self) { columnIndex in
              if let channel = rows[rowIndex][columnIndex], pairs.flatMap({ $0 }).contains(channel) {
                channelToggle(channel)
              } else {
                Color.clear.frame(width: 72, height: 24)
              }
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var atmosRows: [[String?]] {
    let ground = positionedRows(elevated: false)
    let height = positionedRows(elevated: true)
    let fixedRows = [3, 2, 1, 0].map { position in
      let emptyRow: [String?] = [nil, nil, nil]
      let groundRow = ground[position] ?? emptyRow
      let heightRow = height[position] ?? emptyRow
      return groundRow + [heightRow[0], heightRow[2]]
    }
    let names = pairs.flatMap { $0 }
    let placed = Set((Array(ground.values).flatMap { $0 } + Array(height.values).flatMap { $0 }).compactMap { $0 })
    let extraGround = names.filter { !isElevated($0) && !placed.contains($0) }
    let extraHeight = names.filter { isElevated($0) && !placed.contains($0) }
    let groundRows: [[String?]] = stride(from: 0, to: extraGround.count, by: 3).map { (start: Int) in
      (0..<3).map { offset -> String? in
        let index = start + offset
        return extraGround.indices.contains(index) ? extraGround[index] : nil
      }
    }
    let heightRows: [[String?]] = stride(from: 0, to: extraHeight.count, by: 2).map { (start: Int) in
      (0..<2).map { offset -> String? in
        let index = start + offset
        return extraHeight.indices.contains(index) ? extraHeight[index] : nil
      }
    }
    return fixedRows + (0..<max(groundRows.count, heightRows.count)).map { index in
      let groundRow = groundRows.indices.contains(index) ? groundRows[index] : [nil, nil, nil]
      let heightRow = heightRows.indices.contains(index) ? heightRows[index] : [nil, nil]
      return groundRow + heightRow
    }
  }

  private func channelToggle(_ channel: String) -> some View {
    Toggle(
      displayName(channel),
      isOn: Binding(
        get: { isSelected(channel) },
        set: { setSelected(channel, $0) })
    )
    .frame(minWidth: 52, minHeight: 22, alignment: .leading)
    .fixedSize(horizontal: true, vertical: false)
    .contentShape(Rectangle())
    .help("将 \(channel) 声道单独导出为单声道 WAV；按住拖动可多选")
    .accessibilityLabel("\(channel) 单声道 WAV")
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

  private func paintSelection(to point: CGPoint) {
    guard !disabled, let selected = selectionDrag.selected else { return }
    for channel in selectionDrag.move(to: point, frames: frames) {
      setSelected(channel, selected)
    }
  }
}
