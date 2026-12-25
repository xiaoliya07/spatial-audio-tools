import SwiftUI

import os
import simd


enum RoomFeed {
  struct Frame: Sendable {
    var samples: [SIMD4<Float>] = []
    var time = ContinuousClock.now
  }
  private static let buffer = OSAllocatedUnfairLock(initialState: Frame())
  static func publish(_ points: [BRPoint], _ levels: [Float]) {
    buffer.withLockIfAvailable { frame in
      if frame.samples.count != points.count {
        frame.samples = Array(repeating: .zero, count: points.count)
      }
      for i in points.indices {
        let p = points[i]
        let peak = p.lfe == 0 ? max(levels[i], frame.samples[i].w * 0.91) : 0
        frame.samples[i] = SIMD4(p.x,p.y,p.z,peak)
      }
      frame.time = .now
    }
  }
  static func read() -> Frame { buffer.withLock { $0 } }
}

struct ListeningRoomView: View {
  let active: Bool
  @AppStorage("listeningRoom.layoutID") private var layoutID = "5.1.2"
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var highlight: String?

  var body: some View {
    let layout = SpeakerRoomLayout.preset(id: layoutID)
    SpeakerLayoutRoomSceneView(layout: layout, highlightedSpeaker: highlight,
                               interactionEnabled: false)
      .clipShape(RoundedRectangle(cornerRadius: 12))
      .task(id: active && !reduceMotion ? layoutID : "") {
        highlight = nil
        guard active && !reduceMotion else { return }
        let directions = layout.speakers.filter { $0.group != .lfe }.map { speaker in
          let p = speaker.position
          let x = p.x * SpeakerRoomLayout.horizontalScale
          let y = p.y * SpeakerRoomLayout.depthScale
          let z = speaker.group.isOverhead ? hypot(x, y) : 0
          return (speaker.name, simd_normalize(SIMD3<Float>(Float(x),Float(y),Float(z))))
        }
        while !Task.isCancelled {
          let frame = RoomFeed.read()
          var next: String?
          if frame.time.duration(to: .now) < .milliseconds(230),
             let peak = frame.samples.max(by: { $0.w < $1.w }), peak.w > 0.0001 {
            let source = SIMD3(peak.x, peak.y, peak.z)
            if simd_length_squared(source) > 0.000001 {
              next = directions.max { simd_dot($0.1,source) < simd_dot($1.1,source) }?.0
            }
          }
          if highlight != next { highlight = next }
          do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
        }
      }
  }
}
