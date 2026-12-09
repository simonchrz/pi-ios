import Foundation
import PiProto
import SwiftProtobuf
import Testing
@testable import PiKit

@Suite struct SessionPreviewTests {
    private func info(latest: (Bool, String, Int64)? = nil,
                      notice: (Pirc_V1alpha1_NoticeKind, String)? = nil,
                      asking: Bool = false) -> SessionInfo {
        var r = Pirc_V1alpha1_SessionRef()
        r.hostKey = Data(repeating: 1, count: 32)
        r.instanceID = "a"
        var e = Pirc_V1alpha1_SessionEntry()
        e.session = r
        var a = Pirc_V1alpha1_SessionAnnouncement()
        if let latest {
            a.latestMessage.fromUser = latest.0
            a.latestMessage.text = latest.1
            if latest.2 != 0 { a.latestMessage.at.seconds = latest.2 }
        }
        if let notice {
            a.notice.number = 1
            a.notice.kind = notice.0
            a.notice.text = notice.1
        }
        if asking {
            var q = Pirc_V1alpha1_Question()
            q.id = "q1"
            a.questions = [q]
        }
        return SessionInfo(entry: e, announcement: a)
    }

    // MARK: Protokoll (Feld 29, von Hand nachgezogen: Wire-Format prüfen)

    @Test func feld29AusRohenBytes() throws {
        // Feld 29, Länge 10: from_user=true, text="hi", at={seconds: 100}.
        let bytes: [UInt8] = [0xEA, 0x01, 0x0A, 0x08, 0x01, 0x12, 0x02, 0x68, 0x69, 0x1A, 0x02, 0x08, 0x64]
        let a = try Pirc_V1alpha1_SessionAnnouncement(serializedBytes: bytes)
        #expect(a.hasLatestMessage)
        #expect(a.latestMessage.fromUser)
        #expect(a.latestMessage.text == "hi")
        #expect(a.latestMessage.at.seconds == 100)
        #expect(a.unknownFields.data.isEmpty)
        let out: [UInt8] = try a.serializedBytes()
        #expect(out == bytes)
    }

    @Test func rundreiseUndGleichheit() throws {
        var a = Pirc_V1alpha1_SessionAnnouncement()
        a.name = "n"
        a.latestMessage.text = "x"
        let data: [UInt8] = try a.serializedBytes()
        let b = try Pirc_V1alpha1_SessionAnnouncement(serializedBytes: data)
        #expect(a == b)
        var c = b
        c.latestMessage.fromUser = true
        #expect(c != b)
        c.clearLatestMessage()
        #expect(!c.hasLatestMessage)
    }

    @Test func jsonNamen() throws {
        var m = Pirc_V1alpha1_LatestMessage()
        m.fromUser = true
        m.text = "t"
        let json = try m.jsonString()
        #expect(json.contains("\"fromUser\""))
    }

    // MARK: SessionInfo

    @Test func ohneLatestMessageNil() {
        #expect(info().latestMessage == nil)
        #expect(info().preview == nil)
        #expect(info(latest: (true, "", 5)).latestMessage == nil)
    }

    @Test func letzteNachrichtVonSimon() {
        let p = info(latest: (true, "Mach weiter", 1_000)).preview
        #expect(p == SessionPreview(text: "Mach weiter", fromUser: true, style: .normal,
                                    at: Date(timeIntervalSince1970: 1_000)))
    }

    @Test func letzteAntwortOhneZeit() {
        let p = info(latest: (false, "Fertig.", 0)).preview
        #expect(p?.fromUser == false)
        #expect(p?.at == nil)
        #expect(p?.style == .normal)
    }

    @Test func fehlgeschlageneAntwortRot() {
        #expect(info(latest: (false, "⚠ boom", 1)).preview?.style == .failed)
        // Simon kann auch mit ⚠ anfangen.
        #expect(info(latest: (true, "⚠ boom", 1)).preview?.style == .normal)
    }

    @Test func offeneFrageVorLetzterNachricht() {
        let p = info(latest: (false, "Antwort", 1), notice: (.question, "Weiter?"), asking: true).preview
        #expect(p?.text == "Weiter?")
        #expect(p?.style == .question)
    }

    @Test func beantworteteFrageZeigtLetzteNachricht() {
        let p = info(latest: (true, "Ja", 1), notice: (.question, "Weiter?")).preview
        #expect(p?.text == "Ja")
    }

    @Test func alteExtensionZeigtNotice() {
        #expect(info(notice: (.finished, "Fertig")).preview?.text == "Fertig")
        #expect(info(notice: (.failed, "Fehler")).preview?.style == .failed)
        #expect(info(notice: (.finished, "")).preview == nil)
    }

    // MARK: ListTime

    private var berlin: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }

    private func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Date {
        berlin.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }

    @Test func heuteUhrzeit() {
        let now = date(2026, 12, 9, 12, 0)
        #expect(ListTime.text(date(2026, 12, 9, 9, 5), now: now, calendar: berlin) == "09:05")
        #expect(ListTime.text(date(2026, 12, 9, 0, 0), now: now, calendar: berlin) == "00:00")
        // Leicht in der Zukunft (Uhren): trotzdem die Uhrzeit.
        #expect(ListTime.text(date(2026, 12, 9, 12, 1), now: now, calendar: berlin) == "12:01")
    }

    @Test func gestern() {
        let now = date(2026, 12, 9, 0, 30)
        #expect(ListTime.text(date(2026, 12, 8, 23, 59), now: now, calendar: berlin) == "Gestern")
        #expect(ListTime.text(date(2026, 12, 8, 0, 0), now: now, calendar: berlin) == "Gestern")
    }

    @Test func letzteWocheWochentag() {
        let now = date(2026, 12, 9, 12, 0) // Mittwoch
        #expect(ListTime.text(date(2026, 12, 7, 10, 0), now: now, calendar: berlin) == "Montag")
        #expect(ListTime.text(date(2026, 12, 3, 0, 0), now: now, calendar: berlin) == "Donnerstag")
    }

    @Test func älterDatum() {
        let now = date(2026, 12, 9, 12, 0)
        #expect(ListTime.text(date(2026, 12, 2, 23, 59), now: now, calendar: berlin) == "02.12.26")
        #expect(ListTime.text(date(2025, 1, 31, 8, 0), now: now, calendar: berlin) == "31.01.25")
    }
}
