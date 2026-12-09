import CryptoKit
import Foundation
@testable import PiKit

/// Ein minimaler WebSocket-Server für die Tests der echten URLSessionSocket:
/// er spricht den Handshake selbst (BSD-Socket), spiegelt Nachrichten,
/// antwortet auf Pings und kann sich nach dem ersten Dateneingang mit einem
/// eigenen Close-Code verabschieden. Nur für Tests, läuft auf 127.0.0.1.
final class MiniWebSocketServer: @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var connFd: Int32 = -1
    private var running = true
    private(set) var port: UInt16 = 0
    /// Wenn gesetzt, fährt der Server nach dem ersten Dateneingang mit diesem
    /// Code herunter, statt zu spiegeln.
    var closeCodeOnData: UInt16?

    func start() throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else { throw SocketClosed(code: 1006, reason: "socket") }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
        addr.sin_port = 0
        let bindOk = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindOk == 0, listen(listener, 1) == 0 else {
            close(listener)
            throw SocketClosed(code: 1006, reason: "bind/listen")
        }
        // Den tatsächlich belegten Port erfahren.
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        var bound = sockaddr_in()
        let gotName = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(listener, $0, &len)
            }
        }
        guard gotName == 0 else { close(listener); throw SocketClosed(code: 1006, reason: "getsockname") }
        port = UInt16(bigEndian: bound.sin_port)
        lock.withLock { fd = listener }
        Thread { [weak self] in self?.acceptLoop(listener: listener) }.start()
    }

    private func acceptLoop(listener: Int32) {
        while lock.withLock({ running }) {
            let conn = accept(listener, nil, nil)
            if conn < 0 { continue }
            // serve schließt die Verbindung selbst.
            serve(conn)
        }
        close(listener)
    }

    private struct WSFrame {
        var opcode: UInt8
        var payload: Data
    }

    /// Den Handshake und danach die Frame-Schleife; schließt die Verbindung.
    private func serve(_ conn: Int32) {
        lock.withLock { connFd = conn }
        // Wenn stop() schon lief, bevor wir hierherkamen, gibt es kein
        // shutdown auf dieser Verbindung - dann sofort aufhoeren.
        guard lock.withLock({ running }) else { return }
        defer {
            lock.withLock { if connFd == conn { connFd = -1 } }
            close(conn)
        }
        guard let request = readRequest(conn) else { return }
        let key = request
            .components(separatedBy: "\r\n")
            .first { $0.lowercased().hasPrefix("sec-websocket-key:") }?
            .split(separator: ":", maxSplits: 1).dropFirst().first?
            .trimmingCharacters(in: .whitespaces)
        guard let key else { return }
        var digest = Data(key.utf8)
        digest.append(Data("258EAFA5-E914-47DA-95CA-C5AB0DC85B11".utf8))
        let accept = Data(Insecure.SHA1.hash(data: digest)).base64EncodedString()
        let response = "HTTP/1.1 101 Switching Protocols\r\n"
            + "Upgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Accept: \(accept)\r\n\r\n"
        guard write(conn, Data(response.utf8)) else { return }
        while lock.withLock({ running }) {
            guard let frame = readFrame(conn) else { return }
            switch frame.opcode {
            case 0x8: // Close
                return
            case 0x9: // Ping
                guard write(conn, makeFrame(opcode: 0xA, payload: frame.payload)) else { return }
            case 0x1, 0x2:
                if let closeCode = lock.withLock({ self.closeCodeOnData }) {
                    var body = Data()
                    body.append(UInt8(closeCode >> 8))
                    body.append(UInt8(closeCode & 0xFF))
                    _ = write(conn, makeFrame(opcode: 0x8, payload: body))
                    return
                }
                guard write(conn, makeFrame(opcode: frame.opcode, payload: frame.payload)) else { return }
            default:
                break
            }
        }
    }

    private func readRequest(_ conn: Int32) -> String? {
        var text = Data()
        var byte: UInt8 = 0
        while text.suffix(4) != Data("\r\n\r\n".utf8) {
            guard recv(conn, &byte, 1, 0) == 1 else { return nil }
            text.append(byte)
            if text.count > 16_384 { return nil }
        }
        return String(data: text, encoding: .utf8)
    }

    private func readFrame(_ conn: Int32) -> WSFrame? {
        var head = [UInt8](repeating: 0, count: 2)
        guard readExact(conn, &head, 2) else { return nil }
        let opcode = head[0] & 0x0F
        var length = Int(head[1] & 0x7F)
        var offset = 2
        if length == 126 {
            var ext = [UInt8](repeating: 0, count: 2)
            guard readExact(conn, &ext, 2) else { return nil }
            length = (Int(ext[0]) << 8) + Int(ext[1])
            offset = 4
        } else if length == 127 {
            return nil // Riesige Frames braucht der Test nicht.
        }
        let masked = head[1] & 0x80 != 0
        var mask = [UInt8](repeating: 0, count: 4)
        if masked {
            guard readExact(conn, &mask, 4) else { return nil }
            offset += 4
        }
        var payload = Data(count: length)
        guard readExact(conn, &payload, length) else { return nil }
        if masked {
            for i in 0..<length { payload[i] ^= mask[i % 4] }
        }
        _ = offset
        return WSFrame(opcode: opcode, payload: payload)
    }

    private func makeFrame(opcode: UInt8, payload: Data) -> Data {
        var out = Data()
        out.append(0x80 | opcode)
        if payload.count < 126 {
            out.append(UInt8(payload.count))
        } else {
            out.append(126)
            out.append(UInt8(payload.count >> 8))
            out.append(UInt8(payload.count & 0xFF))
        }
        out.append(payload)
        return out
    }

    private func readExact(_ conn: Int32, _ buffer: inout [UInt8], _ count: Int) -> Bool {
        var got = 0
        while got < count {
            let n = buffer.withUnsafeMutableBufferPointer { recv(conn, $0.baseAddress! + got, count - got, 0) }
            if n <= 0 { return false }
            got += n
        }
        return true
    }

    private func readExact(_ conn: Int32, _ data: inout Data, _ count: Int) -> Bool {
        guard count > 0 else { return true }
        var got = 0
        while got < count {
            let n = data.withUnsafeMutableBytes { recv(conn, $0.baseAddress! + got, count - got, 0) }
            if n <= 0 { return false }
            got += n
        }
        return true
    }

    private func write(_ conn: Int32, _ data: Data) -> Bool {
        var sent = 0
        let ok = data.withUnsafeBytes { raw -> Bool in
            while sent < raw.count {
                let n = send(conn, raw.baseAddress!.advanced(by: sent), raw.count - sent, 0)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
        return ok
    }

    /// Beendet den Server; die Verbindung bekommt ein shutdown, damit das
    /// blockierte recv aufwacht (sie schließt sich selbst).
    func stop() {
        lock.withLock {
            running = false
            if connFd >= 0 {
                shutdown(connFd, SHUT_RDWR)
            }
            if fd >= 0 {
                shutdown(fd, SHUT_RDWR)
                close(fd)
                fd = -1
            }
        }
    }
}