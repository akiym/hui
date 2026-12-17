import Testing

@testable import HuiCore

@Test func claudeIconIsWhiteClaudeMarkOnTerracottaCircle() throws {
    let spec = try #require(AgentIconSpec.forKind(.claude))
    #expect(spec.title == "Claude Code")
    #expect(spec.background == IconColor(hex: 0xD97757))
    #expect(spec.glyphFill == .solid(IconColor(hex: 0xFFFFFF)))
    #expect(spec.glyphScale == 0.75)
    #expect(spec.innerRing == nil)
}

@Test func codexIconIsGradientMarkOnWhiteCircle() throws {
    let spec = try #require(AgentIconSpec.forKind(.codex))
    #expect(spec.title == "Codex")
    #expect(spec.background == IconColor(hex: 0xFFFFFF))
    #expect(
        spec.glyphFill
            == .verticalGradient([
                GradientStop(offset: 0, color: IconColor(hex: 0xB1A7FF)),
                GradientStop(offset: 0.5, color: IconColor(hex: 0x7A9DFF)),
                GradientStop(offset: 1, color: IconColor(hex: 0x3941FF)),
            ]))
    #expect(spec.glyphScale == 0.7)
    #expect(spec.innerRing == nil)
}

@Test func openCodeIconIsWhiteMarkOnBlackCircleWithFaintRing() throws {
    let spec = try #require(AgentIconSpec.forKind(.opencode))
    #expect(spec.title == "opencode")
    #expect(spec.background == IconColor(hex: 0x000000))
    #expect(spec.glyphFill == .solid(IconColor(hex: 0xFFFFFF)))
    #expect(spec.glyphScale == 0.75)
    #expect(spec.innerRing == IconColor(hex: 0xFFFFFF, alpha: 0.1))
}

@Test func piIconIsWhiteMarkOnBlackCircleWithFaintRing() throws {
    let spec = try #require(AgentIconSpec.forKind(.pi))
    #expect(spec.title == "Pi")
    #expect(spec.background == IconColor(hex: 0x000000))
    #expect(spec.glyphFill == .solid(IconColor(hex: 0xFFFFFF)))
    #expect(spec.glyphScale == 0.65)
    #expect(spec.innerRing == IconColor(hex: 0xFFFFFF, alpha: 0.1))
}

@Test func otherAgentHasNoIcon() {
    #expect(AgentIconSpec.forKind(.other) == nil)
}

@Test func iconPathDataParsesWithinViewBox() throws {
    let cases: [(String, AgentKind)] = [
        (AgentIconSpec.claudePathData, .claude),
        (AgentIconSpec.codexPathData, .codex),
        (AgentIconSpec.openCodePathData, .opencode),
        (AgentIconSpec.piPathData, .pi),
    ]
    let limit = AgentIconSpec.viewBoxSize + 1e-6
    for (data, kind) in cases {
        let elements = try SVGPath.parse(data)
        #expect(!elements.isEmpty)
        #expect(elements == AgentIconSpec.forKind(kind)?.glyph)
        for element in elements {
            let point: SVGPoint
            switch element {
            case .move(let to), .line(let to), .curve(let to, _, _): point = to
            case .close: continue
            }
            #expect(point.x >= -1e-6 && point.x <= limit)
            #expect(point.y >= -1e-6 && point.y <= limit)
        }
    }
}
