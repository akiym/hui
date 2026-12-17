import Foundation
import Testing

@testable import HuiServer

@Test func huidIsFoundInsideTheHelperBundleOfAnApp() {
    let executable = URL(fileURLWithPath: "/Applications/hui.app/Contents/MacOS/hui")
    let expected = "/Applications/hui.app/Contents/Helpers/hui Helper.app/Contents/MacOS/huid"
    let huid = HelperBundle.huid(forAppExecutable: executable, fileExists: { $0 == expected })
    #expect(huid.path == expected)
}

@Test func huidFallsBackToTheSiblingOfABareBuild() {
    let executable = URL(fileURLWithPath: "/src/hui/.build/debug/hui")
    let huid = HelperBundle.huid(forAppExecutable: executable, fileExists: { _ in false })
    #expect(huid.path == "/src/hui/.build/debug/huid")
}
