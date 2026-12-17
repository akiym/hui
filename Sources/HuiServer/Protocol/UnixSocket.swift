import Foundation

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Server と ServerClient が共有する AF_UNIX の低水準処理。メソッド名の close/read/write がグローバル関数を隠す型から呼べるよう、ここに寄せる
package enum UnixSocket {
    package static func makeStream() -> Int32 {
        #if canImport(Darwin)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        #else
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        guard fd >= 0 else { return fd }
        setCloseOnExec(fd)
        setNoSigPipe(fd)
        return fd
    }

    /// Darwin には MSG_NOSIGNAL が無いので、ソケット単位で SIGPIPE を止める。Linux では send が MSG_NOSIGNAL を付ける
    package static func setNoSigPipe(_ fd: Int32) {
        #if canImport(Darwin)
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    /// path が sun_path に収まらなければ nil
    package static func address(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard !bytes.isEmpty, bytes.count < capacity else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        #if canImport(Darwin)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        #endif
        return addr
    }

    package static func bind(_ fd: Int32, _ addr: sockaddr_un) -> Int32 {
        var addr = addr
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sysBind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    package static func connect(_ fd: Int32, _ addr: sockaddr_un) -> Int32 {
        var addr = addr
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sysConnect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    /// 繋がったブロッキングのソケットを返す。失敗なら (-1, errno)
    package static func connect(path: String) -> (fd: Int32, error: Int32) {
        guard let addr = address(path) else { return (-1, ENAMETOOLONG) }
        let fd = makeStream()
        guard fd >= 0 else { return (-1, errno) }
        while connect(fd, addr) != 0 {
            let error = errno
            if error == EINTR { continue }
            closeFD(fd)
            return (-1, error)
        }
        return (fd, 0)
    }

    /// 繋がっている相手の実効 uid。取れなければ nil
    package static func peerUID(_ fd: Int32) -> uid_t? {
        #if canImport(Darwin)
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
        #else
        // struct ucred と SO_PEERCRED は _GNU_SOURCE 下でしか定義されず、Swift の Glibc モジュールには出てこない
        var credentials: (pid: Int32, uid: UInt32, gid: UInt32) = (0, 0, 0)
        var length = socklen_t(MemoryLayout.size(ofValue: credentials))
        let soPeerCred: Int32 = 17
        guard getsockopt(fd, SOL_SOCKET, soPeerCred, &credentials, &length) == 0 else { return nil }
        return credentials.uid
        #endif
    }

    package static func setCloseOnExec(_ fd: Int32) {
        _ = fcntl(fd, F_SETFD, fcntl(fd, F_GETFD) | FD_CLOEXEC)
    }

    package static func setNonBlocking(_ fd: Int32) {
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    }

    package static func closeFD(_ fd: Int32) {
        #if canImport(Darwin)
        _ = Darwin.close(fd)
        #else
        _ = Glibc.close(fd)
        #endif
    }

    package static func read(_ fd: Int32, _ buffer: inout [UInt8]) -> Int {
        buffer.withUnsafeMutableBytes { raw in
            #if canImport(Darwin)
            Darwin.read(fd, raw.baseAddress, raw.count)
            #else
            Glibc.read(fd, raw.baseAddress, raw.count)
            #endif
        }
    }

    package static func send(_ fd: Int32, _ bytes: UnsafeRawBufferPointer) -> Int {
        #if canImport(Darwin)
        Darwin.send(fd, bytes.baseAddress, bytes.count, 0)
        #else
        Glibc.send(fd, bytes.baseAddress, bytes.count, Int32(MSG_NOSIGNAL))
        #endif
    }

    /// ブロッキングの fd に全部書く。相手が切れていれば false
    package static func sendAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = send(fd, UnsafeRawBufferPointer(rebasing: raw[offset...]))
                if n > 0 { offset += n } else if n < 0 && errno == EINTR { continue } else { return false }
            }
            return true
        }
    }
}

#if canImport(Darwin)
private func sysBind(_ fd: Int32, _ addr: UnsafePointer<sockaddr>, _ len: socklen_t) -> Int32 {
    Darwin.bind(fd, addr, len)
}
private func sysConnect(_ fd: Int32, _ addr: UnsafePointer<sockaddr>, _ len: socklen_t) -> Int32 {
    Darwin.connect(fd, addr, len)
}
#else
private func sysBind(_ fd: Int32, _ addr: UnsafePointer<sockaddr>, _ len: socklen_t) -> Int32 {
    Glibc.bind(fd, addr, len)
}
private func sysConnect(_ fd: Int32, _ addr: UnsafePointer<sockaddr>, _ len: socklen_t) -> Int32 {
    Glibc.connect(fd, addr, len)
}
#endif
