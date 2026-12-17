import Testing

@testable import HuiCore

@Suite struct SidePulseProgramTests {
    @Test func blockedIsRedPulse() {
        #expect(SidePulseProgram.text(for: .blocked, brightness: 100) == "off\n#AA0000 1.6s pulse\nrepeat\n")
    }

    @Test func doneIsSolidTeal() {
        #expect(SidePulseProgram.text(for: .done, brightness: 100) == "#30A0FF 320ms cosine\n")
    }

    @Test func workingStaysOffSoOnlyAlertsLightUp() {
        #expect(
            SidePulseProgram.text(for: .working, brightness: 100) == SidePulseProgram.text(for: .idle, brightness: 100))
    }

    @Test func idleAndUnknownFadeOut() {
        #expect(SidePulseProgram.text(for: .idle, brightness: 100) == "off 320ms cosine\n")
        #expect(SidePulseProgram.text(for: .unknown, brightness: 100) == "off 320ms cosine\n")
    }

    @Test func brightnessGoesFirst() {
        #expect(SidePulseProgram.text(for: .done, brightness: 60) == "brightness 153\n#30A0FF 320ms cosine\n")
        #expect(SidePulseProgram.text(for: .done, brightness: 1) == "brightness 3\n#30A0FF 320ms cosine\n")
    }

    @Test func programsFitDeviceLimits() {
        // LEDS.LED に書けるのは 512 バイト・20 行まで
        for state in [AgentState.unknown, .idle, .working, .done, .blocked] {
            let text = SidePulseProgram.text(for: state, brightness: 50)
            #expect(text.utf8.count <= 512)
            #expect(
                text.split(separator: "\n", omittingEmptySubsequences: false).count - 1 <= 20)
        }
    }
}
