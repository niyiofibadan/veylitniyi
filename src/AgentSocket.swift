// Where agents' hooks report: a socket file in a folder only you can open. It isn't on the network, so
// no web page, other person or other computer can reach it.
//
// Each connection is one small HTTP request, as curl sends it. Most are answered at once. A question
// stays open until it's answered here, or until the agent stops waiting and hangs up.

import Foundation
#if canImport(Darwin)
import Darwin
private let streamType = SOCK_STREAM
#else
import Glibc
private let streamType = Int32(SOCK_STREAM.rawValue)
#endif

/// One open question. It can be answered once.
final class AgentReply: @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32
    private var watch: DispatchSourceRead?
    init(_ fd: Int32) { self.fd = fd }

    /// Returns whether the answer went out. False when the agent had already hung up.
    @discardableResult
    func send(_ body: String = "", status: String = "200 OK") -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard fd >= 0 else { return false }
        let bytes = Array("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
        var sent = 0
        while sent < bytes.count {
            #if canImport(Darwin)
            let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + sent, bytes.count - sent) }
            #else
            let n = bytes.withUnsafeBytes { Glibc.send(fd, $0.baseAddress! + sent, bytes.count - sent, Int32(MSG_NOSIGNAL)) }
            #endif
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { break }
            sent += n
        }
        end()
        return sent == bytes.count
    }

    /// Calls `gone` if the agent hangs up before there's an answer.
    func watchForHangUp(on queue: DispatchQueue, _ gone: @escaping @Sendable () -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard fd >= 0, watch == nil else { return }
        let w = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        w.setEventHandler { [weak self] in
            guard let self, self.hungUp() else { return }
            gone()
        }
        let fd = fd
        w.setCancelHandler { close(fd) }
        watch = w
        w.resume()
    }

    private func hungUp() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard fd >= 0 else { return false }
        var byte: UInt8 = 0
        let n = recv(fd, &byte, 1, Int32(MSG_DONTWAIT))
        if n > 0 || (n < 0 && (errno == EAGAIN || errno == EINTR)) { return false }
        end()
        return true
    }

    /// The watcher, if there is one, closes the socket once it has let go of it.
    private func end() {
        if let watch { watch.cancel() } else { close(fd) }
        fd = -1; watch = nil
    }
    deinit { if fd >= 0 { end() } }
}

final class AgentSocket: @unchecked Sendable {
    enum Problem: Error { case failed(String) }
    static let largest = 8 << 20

    let path: String
    /// Called away from the main thread. Whoever takes the reply must answer it.
    private let heard: @Sendable (_ body: Data, _ app: String?, _ reply: AgentReply) -> Void
    let queue = DispatchQueue(label: "app.veylitniyi.agents", qos: .userInitiated)
    private let readers = DispatchQueue(label: "app.veylitniyi.agents.read", qos: .userInitiated, attributes: .concurrent)
    private let slots = DispatchSemaphore(value: 16)
    private var source: DispatchSourceRead?

    init(path: String, heard: @escaping @Sendable (Data, String?, AgentReply) -> Void) { self.path = path; self.heard = heard }

    func start() throws {
        stop()
        let folder = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [0], room = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count <= room else { throw Problem.failed("The path is too long.") }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let fd = socket(AF_UNIX, streamType, 0)
        guard fd >= 0 else { throw Problem.failed(String(cString: strerror(errno))) }
        unlink(path)          // left behind by a crash
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 64) == 0 else {
            let why = String(cString: strerror(errno)); close(fd); throw Problem.failed(why)
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        s.setEventHandler { [weak self] in self?.take(fd) }
        s.setCancelHandler { close(fd) }
        source = s
        s.resume()
    }

    func stop() {
        guard let source else { return }
        source.cancel(); self.source = nil
        unlink(path)
    }

    private func take(_ listener: Int32) {
        while true {
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { return }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
            var limit = timeval(tv_sec: 2, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            #if canImport(Darwin)
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            #endif
            let reply = AgentReply(fd)
            guard slots.wait(timeout: .now()) == .success else { reply.send(status: "503 Busy"); continue }
            readers.async { [heard, slots] in
                defer { slots.signal() }
                guard let (body, app) = Self.request(fd) else { reply.send(status: "400 Bad Request"); return }
                heard(body, app, reply)
            }
        }
    }

    private static func request(_ fd: Int32) -> (Data, String?)? {
        var got = Data(), chunk = [UInt8](repeating: 0, count: 65_536)
        var head: (length: Int, app: String?, start: Int)?
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if head == nil, let end = got.range(of: Data("\r\n\r\n".utf8)) {
                guard let h = parse(got[got.startIndex..<end.lowerBound]) else { return nil }
                head = (h.length, h.app, end.upperBound)
            }
            if let head, got.count - head.start >= head.length { return (Data(got[head.start..<(head.start + head.length)]), head.app) }
            if head == nil, got.count > 65_536 { return nil }
            let n = recv(fd, &chunk, chunk.count, 0)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return nil }
            got.append(contentsOf: chunk[0..<n])
        }
        return nil
    }

    static func parse(_ head: Data) -> (length: Int, app: String?)? {
        let lines = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n")
        guard lines.first?.hasPrefix("POST /hook ") == true else { return nil }
        var length: Int?, app: String?
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch line[..<colon].lowercased() {
            case "content-length": length = Int(value)
            case "x-app": app = value.isEmpty ? nil : value
            default: break
            }
        }
        guard let length, length >= 0, length <= largest else { return nil }
        return (length, app)
    }
}
