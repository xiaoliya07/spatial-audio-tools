import Foundation

/// Equal one-unit cells; display coordinates are normalized independently.
struct SpeakerRoomGeometry {
    struct Point: Equatable, Sendable {
        let x: Double
        let y: Double
        let z: Double

        var displayCoordinates: Point {
            Point(x: x * 50, y: y * 50, z: z * 100 / SpeakerRoomGeometry.height)
        }
    }

    struct Segment {
        let start: Point
        let end: Point
    }

    static let horizontalDivisions = 4
    static let height = 2.5
    static let horizontalBoundaries = (-2...2).map(Double.init)
    static let corners = [
        Point(x: -2, y: -2, z: 0), Point(x: 2, y: -2, z: 0),
        Point(x: 2, y: 2, z: 0), Point(x: -2, y: 2, z: 0)
    ]

    /// Only the floor is subdivided. Walls retain their outer frame.
    static let segments: [Segment] = {
        var result: [Segment] = []
        for boundary in horizontalBoundaries {
            result.append(Segment(start: Point(x: boundary, y: -2, z: 0),
                                  end: Point(x: boundary, y: 2, z: 0)))
            result.append(Segment(start: Point(x: -2, y: boundary, z: 0),
                                  end: Point(x: 2, y: boundary, z: 0)))
        }
        for index in corners.indices {
            let a = corners[index], b = corners[(index + 1) % corners.count]
            result.append(Segment(start: Point(x: a.x, y: a.y, z: height),
                                  end: Point(x: b.x, y: b.y, z: height)))
            result.append(Segment(start: a, end: Point(x: a.x, y: a.y, z: height)))
        }
        return result
    }()

    static let surfaces: [[Point]] = [corners] + corners.indices.map { index in
        let a = corners[index], b = corners[(index + 1) % corners.count]
        let top = height
        return [a, b, Point(x: b.x, y: b.y, z: top), Point(x: a.x, y: a.y, z: top)]
    }
}
