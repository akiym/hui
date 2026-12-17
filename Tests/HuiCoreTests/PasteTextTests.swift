import Testing

@testable import HuiCore

@Suite struct PasteTextTests {
    @Test func escapesShellSpecialCharacters() {
        #expect(PasteText.escape("/Users/me/My File (1).png") == #"/Users/me/My\ File\ \(1\).png"#)
        #expect(PasteText.escape("it's $HOME") == #"it\'s\ \$HOME"#)
        #expect(
            PasteText.escape(##"a"b`c!d#e&f;g|h*i?j[k]l{m}n<o>p"##)
                == ##"a\"b\`c\!d\#e\&f\;g\|h\*i\?j\[k\]l\{m\}n\<o\>p"##)
        #expect(PasteText.escape("tab\there") == "tab\\\there")
    }

    @Test func escapesBackslashOnce() {
        #expect(PasteText.escape(#"a\b c"#) == #"a\\b\ c"#)
    }

    @Test func leavesOrdinaryPathsAlone() {
        #expect(PasteText.escape("/tmp/日本語-file_1.txt") == "/tmp/日本語-file_1.txt")
    }

    @Test func escapesSymbolFollowedByCombiningMark() {
        #expect(PasteText.escape("a(\u{0301}b") == "a\\(\u{0301}b")
    }

    @Test func joinsFilesWithSpaces() {
        #expect(PasteText.join([.file(path: "/a b"), .file(path: "/c")]) == #"/a\ b /c"#)
    }

    @Test func textIsNotEscaped() {
        #expect(PasteText.join([.text("echo $HOME (x)")]) == "echo $HOME (x)")
        #expect(PasteText.join([.file(path: "/a b"), .text("x y")]) == #"/a\ b x y"#)
    }

    @Test func nothingToPasteIsNil() {
        #expect(PasteText.join([]) == nil)
    }

    // 改行は後ろをコマンドとして実行させ、ESC と ^U は libghostty が空白に置き換えてエスケープ済みのパスを割る
    @Test(arguments: ["\n", "\r", "\u{1B}", "\u{15}", "\u{7F}", "\u{85}", "\t"])
    func fileWithControlCharacterInPathIsNotPasted(_ control: String) {
        #expect(PasteText.join([.file(path: "/tmp/a\(control)b")]) == nil)
    }

    @Test func oneUnsafeFileDiscardsTheWholePaste() {
        let unsafe = PasteItem.file(path: "/tmp/a\nb")
        #expect(PasteText.join([.file(path: "/tmp/ok"), unsafe]) == nil)
        #expect(PasteText.join([unsafe, .file(path: "/tmp/ok")]) == nil)
        #expect(PasteText.join([unsafe, .text("x y")]) == nil)
    }

    @Test func textWithControlCharactersIsPassedThrough() {
        #expect(PasteText.join([.text("a\nb")]) == "a\nb")
        #expect(PasteText.join([.file(path: "/a b"), .text("x\ny\u{1B}")]) == "/a\\ b x\ny\u{1B}")
    }

    @Test func detectsControlCharacters() {
        let strings = ["a\nb", "a\rb", "a\tb", "a\u{0}b", "a\u{1B}b", "a\u{15}b", "a\u{7F}b", "a\u{85}b", "a\u{9B}b"]
        for string in strings {
            #expect(PasteText.containsControlCharacters(string), "\(string.debugDescription)")
        }
    }

    @Test func doesNotTreatOrdinaryCharactersAsControl() {
        // ZWJ(U+200D)は制御文字ではなく書式文字なので、家族の絵文字を含むファイル名は断らない
        let strings = [
            "", "/tmp/日本語-file_1.txt", "/tmp/a b (1).png", "/tmp/👨\u{200D}👩\u{200D}👧.sh", "a\u{0301}", "\u{3000}",
            "\u{A0}",
        ]
        for string in strings {
            #expect(!PasteText.containsControlCharacters(string), "\(string.debugDescription)")
        }
    }
}
