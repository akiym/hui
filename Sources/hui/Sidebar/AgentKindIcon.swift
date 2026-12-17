// ロゴは lobe-icons の Avatar を写したもので、出どころと許諾は NOTICE にある。
import HuiCore
import SwiftUI

struct AgentKindIcon: View {
    static let diameter: CGFloat = 14

    let kind: AgentKind

    var body: some View {
        if let spec = AgentIconSpec.forKind(kind) {
            ZStack {
                Circle().fill(spec.background.color)
                GlyphShape(elements: spec.glyph)
                    .fill(Self.shapeStyle(spec.glyphFill), style: FillStyle(eoFill: true))
                    // グラデーションが viewBox 全体に掛かるよう、枠を glyph の bounding box に縮めない
                    .frame(width: Self.diameter * spec.glyphScale, height: Self.diameter * spec.glyphScale)
                if let ring = spec.innerRing {
                    Circle().strokeBorder(ring.color, lineWidth: 1)
                }
            }
            .frame(width: Self.diameter, height: Self.diameter)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spec.title)
        }
    }

    private static func shapeStyle(_ fill: IconFill) -> AnyShapeStyle {
        switch fill {
        case .solid(let color):
            AnyShapeStyle(color.color)
        case .verticalGradient(let stops):
            AnyShapeStyle(
                LinearGradient(
                    stops: stops.map { Gradient.Stop(color: $0.color.color, location: $0.offset) },
                    startPoint: .top,
                    endPoint: .bottom
                ))
        }
    }
}

private struct GlyphShape: Shape {
    let elements: [SVGPathElement]

    func path(in rect: CGRect) -> Path {
        let scale = rect.width / AgentIconSpec.viewBoxSize
        func point(_ p: SVGPoint) -> CGPoint {
            CGPoint(x: rect.minX + p.x * scale, y: rect.minY + p.y * scale)
        }
        var path = Path()
        for element in elements {
            switch element {
            case .move(let to):
                path.move(to: point(to))
            case .line(let to):
                path.addLine(to: point(to))
            case .curve(let to, let control1, let control2):
                path.addCurve(to: point(to), control1: point(control1), control2: point(control2))
            case .close:
                path.closeSubpath()
            }
        }
        return path
    }
}

extension IconColor {
    fileprivate var color: Color {
        Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255, opacity: alpha)
    }
}
