import Testing

@testable import HuiCore

@Test func emptyTomlGivesDefault() throws { #expect(try ConfigLoader.load(toml: "") == .default) }

@Test func loadsHerdrConfig() throws {
    let toml = """
        onboarding = false
        [keys]
        previous_agent = "prefix+shift+k"
        next_agent = "prefix+shift+j"
        prefix = "ctrl+t"
        split_vertical = "prefix+%"
        split_horizontal = "prefix+\\""
        rename_tab = "prefix+comma"
        [ui]
        pane_borders = true
        [[keys.command]]
        key = "prefix+shift+l"
        type = "shell"
        command = "open \\"${HERDR_ACTIVE_PANE_CWD}\\""
        description = "Open in Finder"
        [sound]
        enabled = true
        path = "Blow.mp3"
        """
    let c = try ConfigLoader.load(toml: toml)
    #expect(c.keymap.prefix == (try KeyChord.parse("ctrl+t")))
    #expect(c.keymap.bindings[.prefixed(try KeyChord.parse("%"))] == .splitVertical)
    #expect(c.keymap.bindings[.prefixed(try KeyChord.parse("v"))] == nil)
    #expect(c.keymap.bindings[.prefixed(try KeyChord.parse("shift+j"))] == .nextAgent)
    #expect(c.keymap.bindings[.prefixed(try KeyChord.parse("shift+l"))] == .command(0))
    #expect(c.commands[0].command.hasPrefix("open"))
    #expect(c.sound == SoundConfig(enabled: true, path: "Blow.mp3"))
}

@Test func arrayBindingsAndRangeExpansion() throws {
    let toml = """
        [keys]
        focus_pane_left = ["prefix+h", "ctrl+alt+h"]
        switch_tab = "prefix+1..9"
        """
    let c = try ConfigLoader.load(toml: toml)
    #expect(c.keymap.bindings[.prefixed(try KeyChord.parse("h"))] == .focusPaneLeft)
    #expect(c.keymap.bindings[.direct(try KeyChord.parse("ctrl+alt+h"))] == .focusPaneLeft)
    #expect(c.keymap.bindings[.prefixed(try KeyChord.parse("7"))] == .switchTab(7))
    #expect(c.keymap == Keymap.default.withAdded(.direct(try KeyChord.parse("ctrl+alt+h")), .focusPaneLeft))
}

@Test func switchTabReplacesAllDefaults() throws {
    let c = try ConfigLoader.load(toml: "[keys]\nswitch_tab = \"alt+1..9\"")
    #expect(c.keymap.bindings[.prefixed(try KeyChord.parse("1"))] == nil)
    #expect(c.keymap.bindings[.direct(try KeyChord.parse("alt+3"))] == .switchTab(3))
}

@Test func switchTabWithoutRangeIsInvalid() {
    #expect(throws: (any Error).self) { try ConfigLoader.load(toml: "[keys]\nswitch_tab = \"prefix+1\"") }
    do { _ = try ConfigLoader.load(toml: "[keys]\nswitch_tab = \"prefix+1\"") } catch {
        guard case .invalidChord(key: "switch_tab", reason: _) = error else {
            Issue.record("unexpected \(error)")
            return
        }
    }
}

@Test func unknownActionIsAnError() {
    #expect(throws: ConfigError.unknownAction("fly")) { try ConfigLoader.load(toml: "[keys]\nfly = \"prefix+f\"") }
}

@Test func duplicateChordIsAnError() {
    let toml = "[keys]\nnew_tab = \"prefix+c\"\nclose_tab = \"prefix+c\""
    #expect(throws: ConfigError.duplicateChord("prefix+c")) { try ConfigLoader.load(toml: toml) }
}

@Test func collisionWithRemainingDefaultIsAnError() {
    #expect(throws: ConfigError.duplicateChord("prefix+c")) {
        try ConfigLoader.load(toml: "[keys]\nzoom = \"prefix+c\"")
    }
}

@Test func prefixMustBeDirect() {
    #expect(throws: ConfigError.prefixMustBeDirect) { try ConfigLoader.load(toml: "[keys]\nprefix = \"prefix+a\"") }
}

@Test func invalidChordNamesTheKey() {
    do { _ = try ConfigLoader.load(toml: "[keys]\nzoom = \"prefix+nope\"") } catch {
        guard case .invalidChord(key: "zoom", reason: _) = error else {
            Issue.record("unexpected \(error)")
            return
        }
        return
    }
    Issue.record("expected error")
}

@Test func invalidTomlIsReportedAsTomlError() {
    do { _ = try ConfigLoader.load(toml: "[keys") } catch {
        guard case .toml = error else {
            Issue.record("unexpected \(error)")
            return
        }
        return
    }
    Issue.record("expected error")
}

extension Keymap {
    fileprivate func withAdded(_ binding: Binding, _ action: Action) -> Keymap {
        var copy = self
        copy.bindings[binding] = action
        return copy
    }
}

@Test func errorDescriptionsAreEnglish() {
    #expect(ConfigError.toml("x").description == "TOML syntax error: x")
    #expect(ConfigError.unknownAction("fly").description == "[keys] unknown action 'fly'")
    #expect(ConfigError.invalidChord(key: "zoom", reason: "r").description == "[keys] zoom: invalid key binding (r)")
    #expect(
        ConfigError.duplicateChord("prefix+c").description == "[keys] key 'prefix+c' is bound to more than one action")
    #expect(ConfigError.prefixMustBeDirect.description == "[keys] prefix cannot start with 'prefix+'")
    #expect(throws: ConfigError.invalidChord(key: "switch_tab", reason: "switch_tab must contain 1..9")) {
        try ConfigLoader.load(toml: "[keys]\nswitch_tab = \"prefix+1\"")
    }
}

@Test func shellSectionIsParsed() throws {
    let c = try ConfigLoader.load(
        toml: "[shell]\ncommand = [\"/bin/bash\", \"--noprofile\", \"--norc\"]\nintegration = \"none\"\n")
    #expect(c.shell == ShellConfig(command: ["/bin/bash", "--noprofile", "--norc"], integration: .none))
    #expect(try ConfigLoader.load(toml: "").shell == ShellConfig())
}

@Test func shellSectionRejectsBadValues() {
    #expect(throws: ConfigError.shell("command must not be empty")) {
        try ConfigLoader.load(toml: "[shell]\ncommand = []\n")
    }
    #expect(throws: ConfigError.shell("command must be an absolute path")) {
        try ConfigLoader.load(toml: "[shell]\ncommand = [\"zsh\"]\n")
    }
    #expect(throws: ConfigError.shell("command must not contain empty strings")) {
        try ConfigLoader.load(toml: "[shell]\ncommand = [\"/bin/zsh\", \"\"]\n")
    }
    #expect(throws: ConfigError.shell("command must not contain empty strings")) {
        try ConfigLoader.load(toml: "[shell]\ncommand = [\"\"]\n")
    }
    #expect(throws: ConfigError.shell("unknown integration 'tcsh'")) {
        try ConfigLoader.load(toml: "[shell]\nintegration = \"tcsh\"\n")
    }
}

@Test func soundPathsPerEventFallBackToPath() throws {
    let c = try ConfigLoader.load(toml: "[sound]\nenabled = true\npath = \"Blow.mp3\"\nblocked_path = \"Ping.mp3\"")
    #expect(c.sound == SoundConfig(enabled: true, path: "Blow.mp3", blockedPath: "Ping.mp3"))
    #expect(c.sound.path(for: .blocked) == "Ping.mp3")
    #expect(c.sound.path(for: .done) == "Blow.mp3")

    let onlyDone = try ConfigLoader.load(toml: "[sound]\nenabled = true\ndone_path = \"Glass.mp3\"")
    #expect(onlyDone.sound.path(for: .done) == "Glass.mp3")
    #expect(onlyDone.sound.path(for: .blocked) == nil)
}

@Test func sidepulseDefaultsToDisabled() throws {
    #expect(try ConfigLoader.load(toml: "").sidepulse == SidePulseConfig(enabled: false, path: nil, brightness: 100))
}

@Test func sidepulseSection() throws {
    let c = try ConfigLoader.load(
        toml: """
            [sidepulse]
            enabled = true
            path = "/Volumes/SidePulse"
            brightness = 60
            """)
    #expect(c.sidepulse == SidePulseConfig(enabled: true, path: "/Volumes/SidePulse", brightness: 60))
}

@Test func sidepulseBrightnessMustBeOneToHundred() {
    for value in [0, 101] {
        #expect(throws: ConfigError.sidepulse("brightness must be 1..100")) {
            try ConfigLoader.load(toml: "[sidepulse]\nbrightness = \(value)\n")
        }
    }
}

@Test func sidepulsePathMustBeAbsolute() {
    #expect(throws: ConfigError.sidepulse("path must be an absolute path")) {
        try ConfigLoader.load(toml: "[sidepulse]\npath = \"~/SidePulse\"\n")
    }
}

@Test func commandPaletteCanBeRebound() throws {
    let c = try ConfigLoader.load(toml: "[keys]\ncommand_palette = \"cmd+shift+p\"")
    #expect(c.keymap.bindings[.direct(try KeyChord.parse("cmd+e"))] == nil)
    #expect(c.keymap.bindings[.direct(try KeyChord.parse("cmd+shift+p"))] == .commandPalette)
}

@Test func agentPaletteCanBeRebound() throws {
    let c = try ConfigLoader.load(toml: "[keys]\nagent_palette = \"cmd+shift+j\"")
    #expect(c.keymap.bindings[.direct(try KeyChord.parse("cmd+shift+e"))] == nil)
    #expect(c.keymap.bindings[.direct(try KeyChord.parse("cmd+shift+j"))] == .agentPalette)
}

@Test func rebindingOntoCommandShiftECollidesWithAgentPalette() {
    #expect(throws: ConfigError.duplicateChord("shift+cmd+e")) {
        try ConfigLoader.load(toml: "[keys]\ncommand_palette = \"cmd+shift+e\"")
    }
}

@Test func customCommandOnCommandECollidesWithDefault() {
    #expect(throws: ConfigError.duplicateChord("cmd+e")) {
        try ConfigLoader.load(toml: "[[keys.command]]\nkey = \"cmd+e\"\ncommand = \"true\"")
    }
}
