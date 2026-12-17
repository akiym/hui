import Foundation

@testable import HuiServer

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct WaitTimeout: Error, CustomStringConvertible {
    var what: String
    var description: String { "timed out waiting for \(what)" }
}

/// sockaddr_un.sun_path は 104 バイト(macOS)しかないので、NSTemporaryDirectory の深いパスは使えない
func shortTemporaryDirectory() throws -> URL {
    let name = "hui-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
    let url = URL(fileURLWithPath: "/tmp", isDirectory: true).appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(
        at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return url
}

func waitUntil(seconds: Double = 10, _ description: String, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition() {
        guard Date() < deadline else { throw WaitTimeout(what: description) }
        try await Task.sleep(for: .milliseconds(50))
    }
}

/// 呼ぶこと自体が huid への問い合わせになる条件を、真になるまで繰り返す
func pollUntil(_ description: String, seconds: Double = 10, _ condition: () async throws -> Bool) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while try await !condition() {
        guard Date() < deadline else { throw WaitTimeout(what: description) }
        try await Task.sleep(for: .milliseconds(50))
    }
}

/// accept も返事もしない相手。止まった huid の代わり
func listeningSocket(at path: String) throws -> Int32 {
    let fd = UnixSocket.makeStream()
    guard fd >= 0, let addr = UnixSocket.address(path), UnixSocket.bind(fd, addr) == 0, listen(fd, 8) == 0 else {
        let error = errno
        if fd >= 0 { UnixSocket.closeFD(fd) }
        throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
    }
    return fd
}
