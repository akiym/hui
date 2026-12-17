import Foundation
import Testing

@testable import hui

private func makeVolume(in root: URL, name: String, files: [String] = ["LEDS.LED"]) throws -> URL {
    let volume = root.appending(path: name, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: volume, withIntermediateDirectories: true)
    for file in files { try Data().write(to: volume.appending(path: file)) }
    return volume
}

@MainActor
@Suite struct SidePulseDeviceTests {
    @Test func discoverUsesConfiguredPathOnlyWhenItHasProgramFile() throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let volume = try makeVolume(in: root, name: "Anything")
        let empty = try makeVolume(in: root, name: "Empty", files: [])
        let device = SidePulseDevice(volumesRoot: root)
        #expect(device.discover(configuredPath: volume.path)?.standardizedFileURL == volume.standardizedFileURL)
        #expect(device.discover(configuredPath: empty.path) == nil)
        #expect(device.discover(configuredPath: root.appending(path: "missing").path) == nil)
    }

    @Test func discoverScansVolumesByNameAndPicksFirstSorted() throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try makeVolume(in: root, name: "Macintosh HD")
        _ = try makeVolume(in: root, name: "SidePulsePro")
        let first = try makeVolume(in: root, name: "SidePulse")
        _ = try makeVolume(in: root, name: "SidePulseNoFile", files: [])
        #expect(
            SidePulseDevice(volumesRoot: root).discover(configuredPath: nil)?.lastPathComponent
                == first.lastPathComponent)
    }

    @Test func discoverMatchesRenamedVolume() throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try makeVolume(in: root, name: "SidePulse 1")
        #expect(SidePulseDevice(volumesRoot: root).discover(configuredPath: nil)?.lastPathComponent == "SidePulse 1")
    }

    @Test func discoverTreatsPermissionDeniedProgramFileAsPresent() throws {
        let root = try shortTemporaryDirectory()
        let volume = try makeVolume(in: root, name: "SidePulse")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: volume.path)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: volume.path)
        #expect(SidePulseDevice(volumesRoot: root).discover(configuredPath: nil)?.lastPathComponent == "SidePulse")
    }

    @Test func discoverReturnsNilWithoutVolumesRoot() throws {
        let root = try shortTemporaryDirectory()
        try FileManager.default.removeItem(at: root)
        #expect(SidePulseDevice(volumesRoot: root).discover(configuredPath: nil) == nil)
    }

    @Test func writeOverwritesExistingProgramInPlace() throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let volume = try makeVolume(in: root, name: "SidePulse")
        let file = volume.appending(path: "LEDS.LED")
        try "#30A0FF 320ms cosine\n#30A0FF 320ms cosine\n".write(to: file, atomically: false, encoding: .utf8)
        let before = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? Int
        try SidePulseDevice(volumesRoot: root).write("off\n", to: volume)
        #expect(try String(contentsOf: file, encoding: .utf8) == "off\n")
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? Int == before)
    }

    @Test func writeWithoutProgramFileIsNotFound() throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let volume = try makeVolume(in: root, name: "SidePulse", files: [])
        #expect(throws: SidePulseDeviceError.notFound) {
            try SidePulseDevice(volumesRoot: root).write("off\n", to: volume)
        }
    }

    @Test func writeDeniedIsReportedAsDenied() throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let volume = try makeVolume(in: root, name: "SidePulse")
        let file = volume.appending(path: "LEDS.LED")
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        #expect(throws: SidePulseDeviceError.denied(EACCES)) {
            try SidePulseDevice(volumesRoot: root).write("off\n", to: volume)
        }
    }

    @Test func keepAliveReadsStatusFileOrTouchesKeepAliveFile() throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let withStatus = try makeVolume(in: root, name: "SidePulse", files: ["LEDS.LED", "STATUS.TXT"])
        try SidePulseDevice(volumesRoot: root).keepAlive(withStatus)
        #expect(!FileManager.default.fileExists(atPath: withStatus.appending(path: "keepalive").path))

        let withoutStatus = try makeVolume(in: root, name: "SidePulsePro")
        try SidePulseDevice(volumesRoot: root).keepAlive(withoutStatus)
        #expect(FileManager.default.fileExists(atPath: withoutStatus.appending(path: "keepalive").path))

        let gone = root.appending(path: "Gone", directoryHint: .isDirectory)
        #expect(throws: SidePulseDeviceError.notFound) { try SidePulseDevice(volumesRoot: root).keepAlive(gone) }
    }

    @Test func discoverSkipsVolumeWhoseProgramFileIsSymlink() throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appending(path: "target")
        try Data().write(to: target)
        let fake = try makeVolume(in: root, name: "SidePulse", files: [])
        try FileManager.default.createSymbolicLink(at: fake.appending(path: "LEDS.LED"), withDestinationURL: target)
        let real = try makeVolume(in: root, name: "SidePulse 1")
        let device = SidePulseDevice(volumesRoot: root)
        #expect(device.discover(configuredPath: nil)?.lastPathComponent == real.lastPathComponent)
        #expect(device.discover(configuredPath: fake.path) == nil)
    }

    @Test func writeDoesNotFollowSymlink() throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appending(path: "target")
        try "keep me\n".write(to: target, atomically: false, encoding: .utf8)
        let volume = try makeVolume(in: root, name: "SidePulse", files: [])
        try FileManager.default.createSymbolicLink(at: volume.appending(path: "LEDS.LED"), withDestinationURL: target)
        #expect(throws: SidePulseDeviceError.io(ELOOP)) {
            try SidePulseDevice(volumesRoot: root).write("off\n", to: volume)
        }
        #expect(try String(contentsOf: target, encoding: .utf8) == "keep me\n")
    }

    @Test func writeRefusesFIFOWithoutBlocking() throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let volume = try makeVolume(in: root, name: "SidePulse", files: [])
        #expect(mkfifo(volume.appending(path: "LEDS.LED").path, 0o600) == 0)
        // 読み手のいない FIFO は、O_NONBLOCK の書き込み用 open が ENXIO で返る
        #expect(throws: SidePulseDeviceError.io(ENXIO)) {
            try SidePulseDevice(volumesRoot: root).write("off\n", to: volume)
        }
    }

    @Test func keepAliveDoesNotFollowSymlinks() throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = root.appending(path: "outside")
        let dangling = try makeVolume(in: root, name: "SidePulse")
        try FileManager.default.createSymbolicLink(
            at: dangling.appending(path: "keepalive"), withDestinationURL: outside)
        #expect(throws: SidePulseDeviceError.io(ELOOP)) { try SidePulseDevice(volumesRoot: root).keepAlive(dangling) }
        #expect(!FileManager.default.fileExists(atPath: outside.path))

        let status = try makeVolume(in: root, name: "SidePulsePro")
        try Data().write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: status.appending(path: "STATUS.TXT"), withDestinationURL: outside)
        #expect(throws: SidePulseDeviceError.io(ELOOP)) { try SidePulseDevice(volumesRoot: root).keepAlive(status) }
    }
}
