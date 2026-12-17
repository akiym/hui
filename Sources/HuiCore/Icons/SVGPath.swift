import Foundation

public struct SVGPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// 座標はすべて絶対。y は下向き(SVG のまま)
public enum SVGPathElement: Equatable, Sendable {
    case move(to: SVGPoint)
    case line(to: SVGPoint)
    case curve(to: SVGPoint, control1: SVGPoint, control2: SVGPoint)
    case close
}

public enum SVGPathError: Error, Equatable {
    case unsupportedCommand(Character)
    case malformed
}

public enum SVGPath {
    public static func parse(_ data: String) throws(SVGPathError) -> [SVGPathElement] {
        var scanner = PathScanner(bytes: Array(data.utf8))
        var elements: [SVGPathElement] = []
        var current = SVGPoint(x: 0, y: 0)
        var start = current
        var command: UInt8?

        while true {
            scanner.skipSeparators()
            guard let next = scanner.peek else { break }

            if isLetter(next) {
                guard "MmLlHhVvCcAaZz".utf8.contains(next) else {
                    throw .unsupportedCommand(Character(UnicodeScalar(next)))
                }
                if command == nil, next != UInt8(ascii: "M"), next != UInt8(ascii: "m") { throw .malformed }
                scanner.index += 1
                command = next
                if next == UInt8(ascii: "Z") || next == UInt8(ascii: "z") {
                    elements.append(.close)
                    current = start
                    command = nil
                    // Z の後に数が続いても引数を取る命令がないので、次の周回で malformed になる
                    continue
                }
            } else if command == nil {
                throw .malformed
            }
            guard let cmd = command else { throw .malformed }

            let relative = cmd >= UInt8(ascii: "a")
            let origin = relative ? current : SVGPoint(x: 0, y: 0)
            switch cmd.uppercased {
            case UInt8(ascii: "M"):
                let to = try scanner.point(offset: origin)
                elements.append(.move(to: to))
                current = to
                start = to
                command = relative ? UInt8(ascii: "l") : UInt8(ascii: "L")
            case UInt8(ascii: "L"):
                let to = try scanner.point(offset: origin)
                elements.append(.line(to: to))
                current = to
            case UInt8(ascii: "H"):
                let x = try scanner.number() + origin.x
                guard x.isFinite else { throw .malformed }
                current = SVGPoint(x: x, y: current.y)
                elements.append(.line(to: current))
            case UInt8(ascii: "V"):
                let y = try scanner.number() + origin.y
                guard y.isFinite else { throw .malformed }
                current = SVGPoint(x: current.x, y: y)
                elements.append(.line(to: current))
            case UInt8(ascii: "C"):
                let c1 = try scanner.point(offset: origin)
                let c2 = try scanner.point(offset: origin)
                let to = try scanner.point(offset: origin)
                elements.append(.curve(to: to, control1: c1, control2: c2))
                current = to
            default:
                let rx = try scanner.number()
                let ry = try scanner.number()
                let rotation = try scanner.number()
                let large = try scanner.flag()
                let sweep = try scanner.flag()
                let to = try scanner.point(offset: origin)
                elements.append(
                    contentsOf: try arc(
                        from: current, to: to, rx: rx, ry: ry, rotation: rotation, large: large, sweep: sweep
                    ))
                current = to
            }
        }
        return elements
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
            || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
    }

    /// SVG 1.1 付録 F.6.5 / F.6.6。端点表現から中心表現に直し、90° 以下ずつの 3 次ベジェで近似する
    private static func arc(
        from p1: SVGPoint, to p2: SVGPoint, rx rawRx: Double, ry rawRy: Double,
        rotation: Double, large: Bool, sweep: Bool
    ) throws(SVGPathError) -> [SVGPathElement] {
        if p1 == p2 { return [] }
        var rx = abs(rawRx)
        var ry = abs(rawRy)
        if rx == 0 || ry == 0 { return [.line(to: p2)] }

        let phi = rotation * .pi / 180
        let cosPhi = cos(phi)
        let sinPhi = sin(phi)
        let dx = (p1.x - p2.x) / 2
        let dy = (p1.y - p2.y) / 2
        let x1 = cosPhi * dx + sinPhi * dy
        let y1 = -sinPhi * dx + cosPhi * dy

        let lambda = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry)
        if lambda > 1 {
            let scale = lambda.squareRoot()
            rx *= scale
            ry *= scale
        }

        let rx2 = rx * rx
        let ry2 = ry * ry
        let numerator = rx2 * ry2 - rx2 * y1 * y1 - ry2 * x1 * x1
        let denominator = rx2 * y1 * y1 + ry2 * x1 * x1
        // 半径がちょうど足りる場合や補正直後は、丸め誤差で負になる
        let coefficient = max(0, numerator / denominator).squareRoot() * (large == sweep ? -1 : 1)
        let cx1 = coefficient * rx * y1 / ry
        let cy1 = -coefficient * ry * x1 / rx
        let cx = cosPhi * cx1 - sinPhi * cy1 + (p1.x + p2.x) / 2
        let cy = sinPhi * cx1 + cosPhi * cy1 + (p1.y + p2.y) / 2

        let theta1 = atan2((y1 - cy1) / ry, (x1 - cx1) / rx)
        let theta2 = atan2((-y1 - cy1) / ry, (-x1 - cx1) / rx)
        var delta = theta2 - theta1
        if !sweep, delta > 0 { delta -= 2 * .pi }
        if sweep, delta < 0 { delta += 2 * .pi }

        // 座標が極端に大きいと二乗でオーバーフローして inf / NaN になり、Int への変換で落ちる
        guard delta.isFinite, cx.isFinite, cy.isFinite, rx.isFinite, ry.isFinite else { throw .malformed }

        let count = max(1, Int((abs(delta) / (.pi / 2) - 1e-9).rounded(.up)))
        let step = delta / Double(count)
        let k = 4.0 / 3.0 * tan(step / 4)

        func map(_ u: Double, _ v: Double) -> SVGPoint {
            SVGPoint(
                x: cx + rx * cosPhi * u - ry * sinPhi * v,
                y: cy + rx * sinPhi * u + ry * cosPhi * v
            )
        }

        var result: [SVGPathElement] = []
        for i in 0..<count {
            let a = theta1 + Double(i) * step
            let b = a + step
            let end = i == count - 1 ? p2 : map(cos(b), sin(b))
            result.append(
                .curve(
                    to: end,
                    control1: map(cos(a) - k * sin(a), sin(a) + k * cos(a)),
                    control2: map(cos(b) + k * sin(b), sin(b) - k * cos(b))
                ))
        }
        return result
    }
}

extension UInt8 {
    fileprivate var uppercased: UInt8 { self >= UInt8(ascii: "a") && self <= UInt8(ascii: "z") ? self - 32 : self }
}

private struct PathScanner {
    let bytes: [UInt8]
    var index = 0

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    var peek: UInt8? { index < bytes.count ? bytes[index] : nil }

    mutating func skipSeparators() {
        while let byte = peek,
            byte == UInt8(ascii: " ") || byte == UInt8(ascii: ",") || byte == 9 || byte == 10 || byte == 13
                || byte == 12
        {
            index += 1
        }
    }

    private func isDigit(_ byte: UInt8?) -> Bool {
        guard let byte else { return false }
        return byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
    }

    mutating func number() throws(SVGPathError) -> Double {
        skipSeparators()
        let begin = index
        if let byte = peek, byte == UInt8(ascii: "+") || byte == UInt8(ascii: "-") { index += 1 }
        var digits = 0
        while isDigit(peek) {
            index += 1
            digits += 1
        }
        if peek == UInt8(ascii: ".") {
            index += 1
            while isDigit(peek) {
                index += 1
                digits += 1
            }
        }
        guard digits > 0 else { throw .malformed }
        if let byte = peek, byte == UInt8(ascii: "e") || byte == UInt8(ascii: "E") {
            index += 1
            if let sign = peek, sign == UInt8(ascii: "+") || sign == UInt8(ascii: "-") { index += 1 }
            guard isDigit(peek) else { throw .malformed }
            while isDigit(peek) { index += 1 }
        }
        guard let value = Double(String(decoding: bytes[begin..<index], as: UTF8.self)), value.isFinite else {
            throw .malformed
        }
        return value
    }

    mutating func point(offset: SVGPoint) throws(SVGPathError) -> SVGPoint {
        let x = try number()
        let y = try number()
        let result = SVGPoint(x: x + offset.x, y: y + offset.y)
        guard result.x.isFinite, result.y.isFinite else { throw .malformed }
        return result
    }

    /// フラグは 1 文字で、後ろに区切りなしで数が続いてよい
    mutating func flag() throws(SVGPathError) -> Bool {
        skipSeparators()
        guard let byte = peek, byte == UInt8(ascii: "0") || byte == UInt8(ascii: "1") else { throw .malformed }
        index += 1
        return byte == UInt8(ascii: "1")
    }
}
