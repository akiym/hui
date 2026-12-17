import Foundation
import Testing

@testable import HuiDaemon
@testable import HuiServer

@Test func resolvesTheNameOfARunningChild() throws {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sleep")
    child.arguments = ["30"]
    try child.run()
    // terminate() の SIGTERM では sleep が終わるまで waitUntilExit が返らないので SIGKILL で止める
    defer {
        kill(child.processIdentifier, SIGKILL)
        child.waitUntilExit()
    }
    // run() は子が sleep を exec し終える前に返ることがあり、その間は別の名前が見える
    let deadline = Date().addingTimeInterval(5)
    var name = ProcessName.of(child.processIdentifier)
    while name != "sleep" && Date() < deadline {
        usleep(10_000)
        name = ProcessName.of(child.processIdentifier)
    }
    #expect(name == "sleep")
}

@Test func resolvesOwnName() {
    #expect(ProcessName.of(getpid()) != nil)
}

@Test func unknownPIDIsNil() {
    // pid_max(Linux 4194304、macOS 99998)を超える値はどの OS でも存在しない
    #expect(ProcessName.of(2_000_000_000) == nil)
}
