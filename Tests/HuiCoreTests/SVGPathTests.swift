import Testing

@testable import HuiCore

private func p(_ x: Double, _ y: Double) -> SVGPoint { SVGPoint(x: x, y: y) }

private func close(_ a: SVGPoint, _ b: SVGPoint, tolerance: Double = 1e-9) -> Bool {
    abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
}

private func closeElements(_ a: [SVGPathElement], _ b: [SVGPathElement]) -> Bool {
    guard a.count == b.count else { return false }
    for (x, y) in zip(a, b) {
        switch (x, y) {
        case (.move(to: let p1), .move(to: let p2)), (.line(to: let p1), .line(to: let p2)):
            if !close(p1, p2) { return false }
        case (
            .curve(to: let t1, control1: let a1, control2: let b1),
            .curve(to: let t2, control1: let a2, control2: let b2)
        ):
            if !(close(t1, t2) && close(a1, a2) && close(b1, b2)) { return false }
        case (.close, .close):
            break
        default:
            return false
        }
    }
    return true
}

private func cubic(_ from: SVGPoint, _ c1: SVGPoint, _ c2: SVGPoint, _ to: SVGPoint, t: Double) -> SVGPoint {
    let u = 1 - t
    let a = u * u * u
    let b = 3 * u * u * t
    let c = 3 * u * t * t
    let d = t * t * t
    return SVGPoint(
        x: a * from.x + b * c1.x + c * c2.x + d * to.x,
        y: a * from.y + b * c1.y + c * c2.y + d * to.y
    )
}

/// 各要素の終点と、曲線を t = 0.25 / 0.5 / 0.75 で評価した点
private func pointsOnPath(_ elements: [SVGPathElement], steps: [Double] = [0.25, 0.5, 0.75]) -> [SVGPoint] {
    var result: [SVGPoint] = []
    var current = p(0, 0)
    var start = p(0, 0)
    for element in elements {
        switch element {
        case .move(let to):
            current = to
            start = to
            result.append(to)
        case .line(let to):
            current = to
            result.append(to)
        case .curve(let to, let c1, let c2):
            for t in steps { result.append(cubic(current, c1, c2, to, t: t)) }
            current = to
            result.append(to)
        case .close:
            current = start
        }
    }
    return result
}

private func lastTo(_ elements: [SVGPathElement]) -> SVGPoint? {
    switch elements.last {
    case .move(let to), .line(let to), .curve(let to, _, _): to
    default: nil
    }
}

private func distance(_ a: SVGPoint, _ b: SVGPoint) -> Double {
    ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
}

@Suite struct SVGPathTests {
    @Test func openCodePathParsesToTwoClosedRectangles() throws {
        let got = try SVGPath.parse("M16 6H8v12h8V6zm4 16H4V2h16v20z")
        let want: [SVGPathElement] = [
            .move(to: p(16, 6)), .line(to: p(8, 6)), .line(to: p(8, 18)), .line(to: p(16, 18)), .line(to: p(16, 6)),
            .close,
            .move(to: p(20, 22)), .line(to: p(4, 22)), .line(to: p(4, 2)), .line(to: p(20, 2)), .line(to: p(20, 22)),
            .close,
        ]
        #expect(closeElements(got, want))
    }

    @Test func relativeAndImplicitRepeatsAreResolved() throws {
        let got = try SVGPath.parse("m1 2 3 4l1 1 2 2h3v-1")
        let want: [SVGPathElement] = [
            .move(to: p(1, 2)), .line(to: p(4, 6)), .line(to: p(5, 7)), .line(to: p(7, 9)), .line(to: p(10, 9)),
            .line(to: p(10, 8)),
        ]
        #expect(closeElements(got, want))
    }

    @Test func packedNumbersAreSplit() throws {
        let got = try SVGPath.parse("M.5.5L-.415-1e1 2E-1,3")
        let want: [SVGPathElement] = [.move(to: p(0.5, 0.5)), .line(to: p(-0.415, -10)), .line(to: p(0.2, 3))]
        #expect(closeElements(got, want))
    }

    @Test func cubicIsResolvedAgainstCurrentPoint() throws {
        let got = try SVGPath.parse("M10 10c1 2 3 4 5 6C0 0 1 1 2 2")
        let want: [SVGPathElement] = [
            .move(to: p(10, 10)),
            .curve(to: p(15, 16), control1: p(11, 12), control2: p(13, 14)),
            .curve(to: p(2, 2), control1: p(0, 0), control2: p(1, 1)),
        ]
        #expect(closeElements(got, want))
    }

    @Test func packedArcFlagsAreRead() throws {
        let got = try SVGPath.parse("M0 0a.117.117 0 00.107.029")
        let to = try #require(lastTo(got))
        #expect(close(to, p(0.107, 0.029)))
    }

    @Test func quarterArcStaysOnCircle() throws {
        let got = try SVGPath.parse("M0 0A10 10 0 0 1 10 10")
        #expect(close(try #require(lastTo(got)), p(10, 10)))
        let points = pointsOnPath(got)
        for point in points {
            #expect(abs(distance(point, p(0, 10)) - 10) <= 0.01)
            #expect(point.x >= -1e-9)
            #expect(point.y <= 10 + 1e-9)
        }
        let fine = pointsOnPath(got, steps: (1..<200).map { Double($0) / 200 })
        #expect(fine.contains { distance($0, p(7.0711, 2.9289)) <= 0.01 })
    }

    @Test func semicircleSweepFlagPicksSide() throws {
        let up = pointsOnPath(try SVGPath.parse("M0 0A5 5 0 0 0 10 0"))
        for point in up {
            #expect(point.y >= -1e-9)
            #expect(abs(distance(point, p(5, 0)) - 5) <= 0.01)
        }
        let down = pointsOnPath(try SVGPath.parse("M0 0A5 5 0 0 1 10 0"))
        for point in down { #expect(point.y <= 1e-9) }
    }

    @Test func rotatedEllipticalArcFollowsRotatedAxes() throws {
        let got = try SVGPath.parse("M0 0A5 10 90 0 1 20 0")
        #expect(close(try #require(lastTo(got)), p(20, 0)))
        let points = pointsOnPath(got)
        for point in points {
            let u = (point.x - 10) / 10
            let v = point.y / 5
            let value = u * u + v * v
            #expect(abs(value - 1) <= 0.01)
            // sweep-flag 1 は画面上で時計回り(y 下向き)なので、左端から右端へは上側(y < 0)を通る
            #expect(point.y <= 1e-9)
        }
        #expect(points.contains { abs($0.y) > 4.9 })
    }

    @Test func largeArcGoesTheLongWayAround() throws {
        let got = try SVGPath.parse("M0 0A5 5 0 1 1 5 5")
        #expect(close(try #require(lastTo(got)), p(5, 5)))
        let points = pointsOnPath(got)
        for point in points { #expect(abs(distance(point, p(5, 0)) - 5) <= 0.01) }
        #expect(points.contains { $0.x > 9.8 })
    }

    @Test func tooSmallRadiusIsScaledUp() throws {
        let points = pointsOnPath(try SVGPath.parse("M0 0A1 1 0 0 1 10 0"))
        for point in points {
            #expect(abs(distance(point, p(5, 0)) - 5) <= 0.01)
            #expect(point.y <= 1e-9)
        }
    }

    @Test func zeroRadiusArcIsALine() throws {
        let got = try SVGPath.parse("M0 0A0 5 0 0 1 10 0")
        #expect(closeElements(got, [.move(to: p(0, 0)), .line(to: p(10, 0))]))
    }

    @Test func arcToCurrentPointIsSkipped() throws {
        let got = try SVGPath.parse("M3 4A5 5 0 0 1 3 4")
        #expect(closeElements(got, [.move(to: p(3, 4))]))
    }

    @Test func unsupportedOrMalformedDataThrows() throws {
        #expect(throws: SVGPathError.unsupportedCommand("Q")) { try SVGPath.parse("M0 0Q1 1 2 2") }
        for bad in ["M0", "L1 1", "1 2", "M0 0A1 1 0 2 1 1 1", "M0 0L1 1 2"] {
            #expect(throws: SVGPathError.malformed) { try SVGPath.parse(bad) }
        }
        #expect(try SVGPath.parse("").isEmpty)
    }

    @Test func overflowingValuesThrowInsteadOfTrapping() {
        for bad in [
            "M0 0A1e400 1 0 0 1 5 5",
            "M0 0L1e400 0A5 5 0 0 1 1 1",
            "M-1e300 -1e300A1 1 0 0 1 1e300 1e300",
            "M1e308 0l1e308 0",
        ] {
            #expect(throws: SVGPathError.malformed) { try SVGPath.parse(bad) }
        }
    }
}
