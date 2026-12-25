import Foundation
import CoreGraphics

@main struct ExportSelectionDragSmoke {
  static func main() {
    let frames = [
      "L": CGRect(x: 0, y: 0, width: 52, height: 22),
      "R": CGRect(x: 64, y: 0, width: 52, height: 22),
      "C": CGRect(x: 0, y: 28, width: 52, height: 22),
      "LFE": CGRect(x: 64, y: 28, width: 52, height: 22),
      "Ls": CGRect(x: 0, y: 56, width: 52, height: 22)
    ]
    var drag = ExportSelectionDrag()
    precondition(drag.move(to: .zero, frames: frames).isEmpty, "Inactive gesture mutated selection")
    drag.begin(at: CGPoint(x: 10, y: 10), selected: false)
    precondition(drag.move(to: CGPoint(x: 10, y: 10), frames: frames) == ["L"], "Initial click")
    precondition(drag.move(to: CGPoint(x: 10, y: 70), frames: frames) == ["C", "Ls"],
                 "Fast vertical drag skipped an intermediate control")
    precondition(drag.selected == false, "Drag changed its initial deselection intent")
    precondition(drag.move(to: CGPoint(x: 10, y: 10), frames: frames).isEmpty,
                 "Retracing toggled previously visited controls")

    drag.begin(at: CGPoint(x: 10, y: 10), selected: true)
    precondition(drag.move(to: CGPoint(x: 100, y: 40), frames: frames) == ["L", "LFE"],
                 "Diagonal drag must follow the pointer, not select its entire bounding rectangle")
    precondition(drag.selected == true, "Next gesture retained the old intent")
    drag.begin(at: CGPoint(x: 120, y: 10), selected: true)
    precondition(drag.move(to: CGPoint(x: -5, y: 10), frames: frames) == ["L", "R"],
                 "Reverse horizontal drag skipped controls")
    drag.begin(at: CGPoint(x: 58, y: 25), selected: false)
    precondition(drag.move(to: CGPoint(x: 58, y: 55), frames: frames).isEmpty,
                 "Moving through a gap selected unrelated channels")
    drag = ExportSelectionDrag()
    precondition(drag.selected == nil && drag.move(to: .zero, frames: frames).isEmpty,
                 "Cancelled gesture retained active selection")
    print("PASS export selection: click, fast sweep, reverse, diagonal, gaps, retracing and reset")
  }
}
