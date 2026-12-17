import AppKit
import HuiCore
import Testing

@testable import hui

@MainActor
@Suite struct PasteboardReadingTests {
    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("hui-test-\(UUID().uuidString)"))
    }

    private func makeFile(_ name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data().write(to: url)
        return url
    }

    // /tmp が /private/tmp に解決されることがあるので、ファイル名だけで比べる。ファイル以外が混じれば nil
    private func fileNames(_ items: [PasteItem]) -> [String]? {
        var names: [String] = []
        for item in items {
            guard case .file(let path) = item else { return nil }
            names.append(URL(fileURLWithPath: path).lastPathComponent)
        }
        return names
    }

    @Test func plainStringIsText() {
        let pb = makePasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("hello world", forType: .string)
        #expect(Clipboard.pasteItems(from: pb) == [.text("hello world")])
        #expect(Clipboard.pasteString(from: pb) == "hello world")
    }

    @Test func twoFileURLsBecomeTwoPaths() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = try makeFile("a b.txt", in: directory)
        let c = try makeFile("c.txt", in: directory)
        let pb = makePasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.writeObjects([a as NSURL, c as NSURL])
        #expect(fileNames(Clipboard.pasteItems(from: pb)) == ["a b.txt", "c.txt"])
        let pasted = try #require(Clipboard.pasteString(from: pb))
        #expect(pasted.contains(#"/a\ b.txt /"#))
        #expect(pasted.hasSuffix("/c.txt"))
    }

    @Test func fileURLWinsOverItsNameString() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = try makeFile("shot 1.png", in: directory)
        let pb = makePasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(a.absoluteString, forType: .fileURL)
        item.setString("shot 1.png", forType: .string)
        pb.writeObjects([item])
        #expect(fileNames(Clipboard.pasteItems(from: pb)) == ["shot 1.png"])
    }

    @Test func fileReferenceURLBecomesPath() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = try makeFile("ref.txt", in: directory)
        // Swift の URL や writeObjects を通すとふつうのパスの URL に直されることがあるので、参照 URL の文字列を item に直接書く
        let unmanagedReference = try #require(CFURLCreateFileReferenceURL(nil, a as CFURL, nil))
        let reference = unmanagedReference.takeRetainedValue() as NSURL
        let referenceString = try #require(reference.absoluteString)
        let pb = makePasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(referenceString, forType: .fileURL)
        pb.writeObjects([item])
        #expect(pb.string(forType: .fileURL)?.contains("/.file/id=") == true)
        #expect(fileNames(Clipboard.pasteItems(from: pb)) == ["ref.txt"])
        #expect(!(Clipboard.pasteString(from: pb) ?? "").contains("/.file/id="))
    }

    @Test func fileWithControlCharacterInNameIsNotPasted() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = try makeFile("a\nb.txt", in: directory)
        let pb = makePasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.writeObjects([a as NSURL])
        #expect(fileNames(Clipboard.pasteItems(from: pb)) == ["a\nb.txt"])
        // 断ったことを音で知らせるので、このテストは 1 回ビープが鳴る
        #expect(Clipboard.pasteString(from: pb) == nil)
    }

    @Test func emptyPasteboardHasNothingToPaste() {
        let pb = makePasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        #expect(Clipboard.pasteString(from: pb) == nil)
    }
}
