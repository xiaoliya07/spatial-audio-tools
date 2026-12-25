import CoreGraphics

/// Hit-tests the swept pointer segment so fast drags don't skip small controls.
struct ExportSelectionDrag {
  private(set) var selected: Bool?
  private var previousPoint: CGPoint = .zero
  private var visited: Set<String> = []

  mutating func begin(at point: CGPoint, selected: Bool) {
    self.selected = selected
    previousPoint = point
    visited = []
  }

  mutating func move(to point: CGPoint, frames: [String: CGRect]) -> [String] {
    guard selected != nil else { return [] }
    defer { previousPoint = point }
    return frames.keys.sorted().filter { key in
      guard !visited.contains(key), let frame = frames[key],
            intersects(frame, from: previousPoint, to: point) else { return false }
      visited.insert(key)
      return true
    }
  }

  private func intersects(_ frame: CGRect, from start: CGPoint, to end: CGPoint) -> Bool {
    var lower: CGFloat = 0
    var upper: CGFloat = 1
    for (origin, delta, minimum, maximum) in [
      (start.x, end.x - start.x, frame.minX, frame.maxX),
      (start.y, end.y - start.y, frame.minY, frame.maxY)
    ] {
      if delta == 0 {
        if origin < minimum || origin > maximum { return false }
      } else {
        let first = (minimum - origin) / delta
        let last = (maximum - origin) / delta
        lower = max(lower, min(first, last))
        upper = min(upper, max(first, last))
        if lower > upper { return false }
      }
    }
    return true
  }
}
