import Foundation
import Testing
@testable import PiKit

// Die echte URLSessionSocket gegen einen lokalen Mini-Server (keine Mocks)
// und die reine Abbildung des Close-Grunds.

private func withTimeout<T: Sendable>(_ what: String, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await body() }
        group.addTask {
            try await Task.sleep(for: .seconds(10))
            Issue.record("Zeitüberschreitung: \(what)")
            throw CancellationError()
        }
        let value = try await group.next()!
        group.cancelAll()
        return value
    }
}

@Suite struct URLSessionSocketTests {
    @Test func closedBildenDenCloseGrundAb() {
        #expect(URLSessionSocket.closed(code: .normalClosure, reason: nil) == SocketClosed(code: 1000, reason: ""))
        #expect(URLSessionSocket.closed(code: .init(rawValue: 1008)!, reason: Data("key revoked".utf8)) == SocketClosed(code: 1008, reason: "key revoked"))
        #expect(URLSessionSocket.closed(code: .invalid, reason: nil) == nil)
        #expect(SocketClosed(code: 1008, reason: "").isRevoked)
        #expect(!SocketClosed(code: 1000, reason: "").isRevoked)
    }

    @MainActor private func server() throws -> (MiniWebSocketServer, URL) {
        let server = MiniWebSocketServer()
        try server.start()
        return (server, URL(string: "ws://127.0.0.1:\(server.port)")!)
    }

    @MainActor @Test func sendtUndEmpfangtRundUM() async throws {
        let (server, url) = try server()
        let socket = URLSessionConnector().connect(to: url, maxMessageBytes: 1 << 20)
        try await withTimeout("Verbindung") {
            try await socket.send(Data([1, 2, 3]))
            let echo = try await socket.receive()
            #expect(echo == Data([1, 2, 3]))
        }
        socket.close()
        server.stop()
    }

    // Ping auf einer eigenen, frischen Verbindung: MACOS 27 (Beta) haengt
    // sendPing ab und zu, wenn direkt vorher gesendet/empfangen wurde -
    // auch gegen einen Python-Server. Getrennt ist der Test stabil.
    @MainActor @Test func pingWirdBeantwortet() async throws {
        let (server, url) = try server()
        let socket = URLSessionConnector().connect(to: url, maxMessageBytes: 1 << 20)
        _ = try await withTimeout("Ping") { try await socket.ping() }
        socket.close()
        server.stop()
    }

    @MainActor @Test func closeBeendetDasEmpfangen() async throws {
        let (server, url) = try server()
        let socket = URLSessionConnector().connect(to: url, maxMessageBytes: 1 << 20)
        socket.close()
        // Nach einem eigenen Close kommt keine Nachricht mehr; wie das
        // endet (Cancel oder Close-Code) ist URLSession überlassen.
        do {
            _ = try await withTimeout("Ende") { try await socket.receive() }
            Issue.record("receive haette werfen muessen")
        } catch is SocketClosed {
            // Ein sauberer Close-Code waere auch okay.
        } catch {
            // Cancel durch URLSession: ebenfalls okay.
        }
        server.stop()
    }

    @MainActor @Test func entferntenschluesselKamAlsRevokedAn() async throws {
        let (server, url) = try server()
        server.closeCodeOnData = 1008
        let socket = URLSessionConnector().connect(to: url, maxMessageBytes: 1 << 20)
        try await withTimeout("Widerruf") {
            try await socket.send(Data([9]))
            do {
                _ = try await socket.receive()
                Issue.record("receive haette werfen muessen")
            } catch let closed as SocketClosed {
                #expect(closed.code == 1008)
                #expect(closed.isRevoked)
            }
        }
        socket.close()
        server.stop()
    }
}

@Suite struct DeviceKeyMoreTests {
    @Test func kaputterSchluesselWirdAbgelehnt() {
        #expect(throws: (any Error).self) {
            _ = try DeviceKey(rawRepresentation: Data([1, 2, 3]))
        }
    }

    @Test func publicKeyTextIstBase64url() throws {
        let seed = Data((0..<32).map { UInt8($0) })
        let key = try DeviceKey(rawRepresentation: seed)
        // Ohne + / = ; nur Buchstaben, Ziffern, - und _.
        let text = key.publicKeyText
        #expect(text.count == 43)
        #expect(text.rangeOfCharacter(from: CharacterSet(charactersIn: "+/=")) == nil)
        let expected = key.publicKey.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        #expect(text == expected)
    }

    @MainActor @Test func keychainLiestSchreibtUndLoescht() throws {
        let store = KeychainStore(service: "test-\(UUID().uuidString)")
        #expect(try store.read("schluessel") == nil)
        try store.write("schluessel", Data("geheim".utf8))
        #expect(try store.read("schluessel") == Data("geheim".utf8))
        // Ein zweites Schreiben überschreibt.
        try store.write("schluessel", Data("neu".utf8))
        #expect(try store.read("schluessel") == Data("neu".utf8))
        try store.delete("schluessel")
        #expect(try store.read("schluessel") == nil)
        // Löschen ohne Eintrag wirft nicht.
        try store.delete("schluessel")
    }
}