import AppKit
import Foundation
import HuiCore
import Testing

@testable import hui

@MainActor
private final class FakeDeviceIO: SidePulseDeviceIO {
    var volume: URL?
    var writes: [String] = []
    var keepAlives = 0
    var writeFailure: SidePulseDeviceError?
    var keepAliveFailure: SidePulseDeviceError?

    func discover(configuredPath: String?) -> URL? { volume }
    func write(_ program: String, to volume: URL) throws(SidePulseDeviceError) {
        if let writeFailure { throw writeFailure }
        writes.append(program)
    }
    func keepAlive(_ volume: URL) throws(SidePulseDeviceError) {
        if let keepAliveFailure { throw keepAliveFailure }
        keepAlives += 1
    }
}

private let volume = URL(fileURLWithPath: "/Volumes/SidePulse", isDirectory: true)
private let off = "off 320ms cosine\n"
private let red = "off\n#AA0000 1.6s pulse\nrepeat\n"

@MainActor private func make(_ io: FakeDeviceIO, brightness: Int = 100) -> (SidePulseController, NotificationCenter) {
    let center = NotificationCenter()
    let controller = SidePulseController(
        config: SidePulseConfig(enabled: true, brightness: brightness), io: io, notifications: center)!
    return (controller, center)
}

@MainActor
@Suite struct SidePulseControllerTests {
    @Test func disabledIsNil() {
        #expect(
            SidePulseController(
                config: SidePulseConfig(enabled: false), io: FakeDeviceIO(), notifications: NotificationCenter()) == nil
        )
    }

    @Test func writesOffOnDiscoveryEvenWhenNothingChanged() {
        let io = FakeDeviceIO()
        io.volume = volume
        let (controller, _) = make(io)
        #expect(controller.volume == volume)
        #expect(io.writes == [off])
        controller.sync(.unknown)
        #expect(io.writes == [off])
    }

    @Test func writesOnlyWhenRollupChanges() {
        let io = FakeDeviceIO()
        io.volume = volume
        let (controller, _) = make(io)
        controller.sync(.blocked)
        controller.sync(.blocked)
        controller.sync(.idle)
        #expect(io.writes == [off, red, off])
    }

    @Test func noDeviceMeansNoWritesUntilMounted() {
        let io = FakeDeviceIO()
        let (controller, center) = make(io)
        controller.sync(.blocked)
        #expect(io.writes.isEmpty && controller.volume == nil)
        io.volume = volume
        center.post(
            name: NSWorkspace.didMountNotification, object: nil, userInfo: [NSWorkspace.volumeURLUserInfoKey: volume])
        #expect(io.writes == [red])
    }

    @Test func unmountDropsDeviceAndRemountWritesCurrentState() {
        let io = FakeDeviceIO()
        io.volume = volume
        let (controller, center) = make(io)
        controller.sync(.done)
        io.volume = nil
        center.post(
            name: NSWorkspace.didUnmountNotification, object: nil, userInfo: [NSWorkspace.volumeURLUserInfoKey: volume])
        #expect(controller.volume == nil)
        controller.sync(.blocked)
        io.volume = volume
        center.post(
            name: NSWorkspace.didMountNotification, object: nil, userInfo: [NSWorkspace.volumeURLUserInfoKey: volume])
        #expect(io.writes.last == red)
    }

    @Test func keepAliveFailureDropsDeviceAndMountRestores() {
        let io = FakeDeviceIO()
        io.volume = volume
        let (controller, center) = make(io)
        controller.keepAliveTick()
        #expect(io.keepAlives == 1)
        io.keepAliveFailure = .io(EIO)
        io.volume = nil
        controller.keepAliveTick()
        #expect(controller.volume == nil)
        controller.keepAliveTick()
        #expect(io.keepAlives == 1)
        io.keepAliveFailure = nil
        io.volume = volume
        center.post(
            name: NSWorkspace.didMountNotification, object: nil, userInfo: [NSWorkspace.volumeURLUserInfoKey: volume])
        #expect(controller.volume == volume && io.writes == [off, off])
    }

    @Test func wakeRewritesSameState() {
        let io = FakeDeviceIO()
        io.volume = volume
        let (controller, center) = make(io)
        controller.sync(.blocked)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(io.writes == [off, red, red])
    }

    @Test func wakeRediscoversLostDevice() {
        let io = FakeDeviceIO()
        io.volume = volume
        let (controller, center) = make(io)
        io.keepAliveFailure = .io(EIO)
        controller.keepAliveTick()
        #expect(controller.volume == nil)
        io.keepAliveFailure = nil
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(controller.volume == volume && io.writes.last == off)
    }

    @Test func deniedWriteDropsDeviceAndLogsOnce() {
        let io = FakeDeviceIO()
        io.volume = volume
        io.writeFailure = .denied(EPERM)
        let (controller, _) = make(io)
        #expect(controller.volume == nil && controller.isDenied)
        controller.sync(.blocked)
        #expect(io.writes.isEmpty)
        io.writeFailure = nil
        controller.rediscover()
        #expect(controller.volume == volume && !controller.isDenied && io.writes == [red])
    }

    @Test func brightnessAppliesToEveryWrite() {
        let io = FakeDeviceIO()
        io.volume = volume
        let (controller, _) = make(io, brightness: 60)
        controller.sync(.done)
        #expect(io.writes == ["brightness 153\n" + off, "brightness 153\n#30A0FF 320ms cosine\n"])
    }

    @Test func shutdownWritesOffAndStopsReacting() {
        let io = FakeDeviceIO()
        io.volume = volume
        let (controller, center) = make(io)
        controller.sync(.blocked)
        controller.shutdown()
        #expect(io.writes == [off, red, off] && controller.volume == nil)
        controller.sync(.done)
        center.post(
            name: NSWorkspace.didMountNotification, object: nil, userInfo: [NSWorkspace.volumeURLUserInfoKey: volume])
        #expect(io.writes == [off, red, off])
    }
}
