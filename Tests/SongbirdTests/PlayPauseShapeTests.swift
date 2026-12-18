import Testing

#if canImport(DesignSystem)
import DesignSystem
import SwiftUI

struct PlayPauseShapeTests {
    @Test func playUsesTwoClosedPolygonsAndAnOpticalOffset() {
        expectPolygons(progress: 0, expected: Self.playVertices)
    }

    @Test func pauseUsesTwoClosedBarsWithoutAnOpticalOffset() {
        expectPolygons(progress: 1, expected: Self.pauseVertices)
    }

    @Test func midpointInterpolatesEveryVertexAndTheOpticalOffset() {
        expectPolygons(
            progress: 0.5,
            expected: [
                [CGPoint(x: 8, y: 0), CGPoint(x: 43, y: 12.5), CGPoint(x: 43, y: 87.5), CGPoint(x: 8, y: 100)],
                [CGPoint(x: 63, y: 12.5), CGPoint(x: 98, y: 25), CGPoint(x: 98, y: 75), CGPoint(x: 63, y: 87.5)],
            ])
    }

    @Test(arguments: [CGFloat(-2), -0.1])
    func progressBelowZeroDrawsPlay(progress: CGFloat) {
        expectPolygons(progress: progress, expected: Self.playVertices)
    }

    @Test(arguments: [CGFloat(1.1), 3])
    func progressAboveOneDrawsPause(progress: CGFloat) {
        expectPolygons(progress: progress, expected: Self.pauseVertices)
    }

    @Test func scalesIntoANonsquareRectangleWithANonzeroOrigin() {
        expectPolygons(
            progress: 0.5, rect: CGRect(x: 13, y: -17, width: 200, height: 80),
            expected: [
                [CGPoint(x: 29, y: -17), CGPoint(x: 99, y: -7), CGPoint(x: 99, y: 53), CGPoint(x: 29, y: 63)],
                [CGPoint(x: 139, y: -7), CGPoint(x: 209, y: 3), CGPoint(x: 209, y: 43), CGPoint(x: 139, y: 53)],
            ])
    }

    @Test func animatableDataReadsAndWritesProgress() {
        var shape = PlayPauseShape(progress: 0.25)
        #expect(shape.animatableData == 0.25)

        shape.animatableData = 0.75
        #expect(shape.progress == 0.75)
    }

    private func expectPolygons(
        progress: CGFloat,
        rect: CGRect = CGRect(x: 0, y: 0, width: 100, height: 100),
        expected: [[CGPoint]],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        var polygons: [[CGPoint]] = []
        var currentVertices: [CGPoint] = []
        var commands: [String] = []
        PlayPauseShape(progress: progress).path(in: rect).forEach { element in
            switch element {
            case .move(to: let point):
                commands.append("move")
                currentVertices = [point]
            case .line(to: let point):
                commands.append("line")
                currentVertices.append(point)
            case .closeSubpath:
                commands.append("close")
                polygons.append(currentVertices)
                currentVertices = []
            case .quadCurve, .curve:
                commands.append("curve")
            }
        }

        #expect(
            commands == ["move", "line", "line", "line", "close", "move", "line", "line", "line", "close"],
            sourceLocation: sourceLocation)
        #expect(polygons.count == expected.count, sourceLocation: sourceLocation)
        for (actualVertices, expectedVertices) in zip(polygons, expected) {
            #expect(actualVertices.count == expectedVertices.count, sourceLocation: sourceLocation)
            for (actual, expected) in zip(actualVertices, expectedVertices) {
                #expect(abs(actual.x - expected.x) < 1e-9, sourceLocation: sourceLocation)
                #expect(abs(actual.y - expected.y) < 1e-9, sourceLocation: sourceLocation)
            }
        }
    }

    private static let playVertices: [[CGPoint]] = [
        [CGPoint(x: 6, y: 0), CGPoint(x: 56, y: 25), CGPoint(x: 56, y: 75), CGPoint(x: 6, y: 100)],
        [CGPoint(x: 56, y: 25), CGPoint(x: 106, y: 50), CGPoint(x: 106, y: 50), CGPoint(x: 56, y: 75)],
    ]

    private static let pauseVertices: [[CGPoint]] = [
        [CGPoint(x: 10, y: 0), CGPoint(x: 30, y: 0), CGPoint(x: 30, y: 100), CGPoint(x: 10, y: 100)],
        [CGPoint(x: 70, y: 0), CGPoint(x: 90, y: 0), CGPoint(x: 90, y: 100), CGPoint(x: 70, y: 100)],
    ]
}
#else
@Test(.disabled("DesignSystem is iOS-only and is not a dependency of the native macOS test target."))
func playPauseShapeNeedsNativeTestTargetAccess() {}
#endif
