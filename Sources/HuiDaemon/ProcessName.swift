import Foundation

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// pid の実行ファイル名(`comm`。tmux が出すものと同じ)を引く。整形はしない
public enum ProcessName {
    public static func of(_ pid: pid_t) -> String? {
        let name = lookup(pid)
        guard let name, !name.isEmpty else { return nil }
        return name
    }

    #if canImport(Darwin)
    private static func lookup(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
    #else
    private static func lookup(_ pid: pid_t) -> String? {
        guard let text = try? String(contentsOfFile: "/proc/\(pid)/comm", encoding: .utf8) else { return nil }
        return text.hasSuffix("\n") ? String(text.dropLast()) : text
    }
    #endif
}
