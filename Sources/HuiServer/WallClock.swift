import Foundation

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

package enum WallClock {
    /// プロセスをまたいで重ならない名前(launchd の label、一時ファイル)を作るのに使う
    package static func nanoseconds() -> UInt64 {
        var now = timespec()
        clock_gettime(CLOCK_REALTIME, &now)
        return UInt64(now.tv_sec) * 1_000_000_000 + UInt64(now.tv_nsec)
    }
}
