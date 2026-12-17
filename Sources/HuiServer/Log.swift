import Foundation

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// huid の stderr はログファイルに向けられるので、1 行を 1 回の write で書いて他の出力と混ざらないようにする
public func log(_ message: String) {
    let line = "\(Date.now.formatted(.iso8601)) \(message)\n"
    var bytes = Array(line.utf8)
    var offset = 0
    while offset < bytes.count {
        let n = bytes.withUnsafeMutableBytes { write(2, $0.baseAddress! + offset, $0.count - offset) }
        if n > 0 { offset += n } else if n < 0 && errno == EINTR { continue } else { break }
    }
}
