import Foundation

/// Equal one-unit cells; display coordinates are normalized independently.
struct SpeakerRoomGeometry {
    struct Point: Equatable, Sendable {
        let x: Double
        let y: Double
        let z: Double

        var displayCoordinates: Point {
            Point(x: x * 50, y: y * 50, z: z * 100 / 3)
        }
    }

    struct Segment {
        let start: Point
        let end: Point
    }

    static let horizontalDivisions = 4
    static let verticalDivisions = 3
    static let horizontalBoundaries = (-2...2).map(Double.init)
    static let heightBoundaries = (0...3).map(Double.init)
    static let corners = [
        Point(x: -2, y: -2, z: 0), Point(x: 2, y: -2, z: 0),
        Point(x: 2, y: 2, z: 0), Point(x: -2, y: 2, z: 0)
    ]

    /// Floor: 4 × 4. Each wall: 4 × 3. Shared edges are drawn once.
    static let segments: [Segment] = {
        var result: [Segment] = []
        for boundary in horizontalBoundaries {
            result.append(Segment(start: Point(x: boundary, y: -2, z: 0),
                                  end: Point(x: boundary, y: 2, z: 0)))
            result.append(Segment(start: Point(x: -2, y: boundary, z: 0),
                                  end: Point(x: 2, y: boundary, z: 0)))
        }
        for height in heightBoundaries.dropFirst() {
            for index in corners.indices {
                let a = corners[index], b = corners[(index + 1) % corners.count]
                result.append(Segment(start: Point(x: a.x, y: a.y, z: height),
                                      end: Point(x: b.x, y: b.y, z: height)))
            }
        }
        for x in horizontalBoundaries {
            for y in horizontalBoundaries where abs(x) == 2 || abs(y) == 2 {
                result.append(Segment(start: Point(x: x, y: y, z: 0),
                                      end: Point(x: x, y: y, z: 3)))
            }
        }
        return result
    }()

    static let surfaces: [[Point]] = [corners] + corners.indices.map { index in
        let a = corners[index], b = corners[(index + 1) % corners.count]
        return [a, b, Point(x: b.x, y: b.y, z: 3), Point(x: a.x, y: a.y, z: 3)]
    }

    /// Orthographic camera centered on the room, with no perspective division.
    static func project(_ point: Point, yaw: Double, pitch: Double) -> Point {
        let x = point.x * cos(yaw) - point.y * sin(yaw)
        let depth = point.x * sin(yaw) + point.y * cos(yaw)
        let height = point.z - 1.5
        return Point(x: x,
                     y: height * cos(pitch) - depth * sin(pitch),
                     z: depth * cos(pitch) + height * sin(pitch))
    }
}
