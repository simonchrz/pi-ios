import PiProto
import SwiftUI
import Testing
import UIKit
@testable import pi
@testable import PiKit

/// Wer am Ende des Verlaufs stand, zur Liste zurückgeht und die Session
/// wieder öffnet, steht wieder ganz am Ende (13.12.: eine Zeile davor).
/// Läuft durch die echte ChatView in einer NavigationSplitView wie in
/// SessionsView, in einem eigenen Fenster der Host-App.
@MainActor
@Suite(.serialized) struct ChatReopenScrollTests {
    /// Wie die Sessionliste: Auswahl schiebt den Chat auf den Stapel.
    @Observable final class Nav {
        var selection: String?
        /// Für den Wechsel in den Hintergrund und zurück.
        var phase: ScenePhase = .active
    }

    /// Aufgebaut wie SessionsView: Liste mit Tags, Auswahl schiebt den Chat
    /// (auf iPhone-Größe die kompakte NavigationSplitView) auf den Stapel.
    struct Host: View {
        let nav: Nav
        let client: PiClient

        var body: some View {
            @Bindable var nav = nav
            NavigationSplitView {
                List(selection: $nav.selection) {
                    ForEach(client.sortedSessions) { s in
                        Text(s.info.title).tag(s.id)
                    }
                }
                .navigationTitle("pi")
            } detail: {
                if let selection = nav.selection, client.sessions[selection] != nil {
                    ChatView(sessionID: selection)
                        .id(selection)
                } else {
                    ContentUnavailableView("Session wählen", systemImage: "bubble.left.and.text.bubble.right")
                }
            }
            .environment(\.scenePhase, nav.phase)
        }
    }

    /// Eine Frage und eine Antwort mittlerer Länge, wie sie nachkommen.
    static func turn(_ i: Int) -> [Pirc_V1alpha1_ConversationItem] {
        var q = Pirc_V1alpha1_ConversationItem()
        q.entryID = "n\(i)q"
        var u = Pirc_V1alpha1_UserMessage()
        u.text = "Neue Frage \(i)"
        q.body = .userMessage(u)
        var a = Pirc_V1alpha1_ConversationItem()
        a.entryID = "n\(i)a"
        var m = Pirc_V1alpha1_AssistantMessage()
        m.messageID = "n\(i)m"
        var b = Pirc_V1alpha1_ContentBlock()
        b.body = .text("Neue Antwort \(i).\n\nNoch ein Absatz, damit sie etwas Höhe hat.")
        m.content = [b]
        a.body = .assistantMessage(m)
        return [q, a]
    }

    static func client(items count: Int) throws -> (PiClient, String) {
        let client = PiClient(store: MemoryStore(), deviceLabel: "test")
        var r = Pirc_V1alpha1_SessionRef()
        r.hostKey = Data(repeating: 1, count: 32)
        r.instanceID = "i"
        r.sessionID = "s"
        var a = Pirc_V1alpha1_SessionAnnouncement()
        a.name = "Lang"
        var e = Pirc_V1alpha1_SessionEntry()
        e.session = r
        e.payload = try a.serializedBytes()
        var list = Pirc_V1alpha1_SessionList()
        list.sessions = [e]
        var f = Pirc_V1alpha1_Frame()
        f.body = .sessionList(list)
        client.onFrame(f)
        let s = try #require(client.sessions.values.first)

        var h = Pirc_V1alpha1_History()
        let words = "Lorem ipsum dolor sit amet, consetetur sadipscing elitr, sed diam nonumy eirmod tempor"
        for i in 0..<count {
            var it = Pirc_V1alpha1_ConversationItem()
            it.entryID = "e\(i)"
            it.turnID = "t\(i / 2)"
            if i.isMultiple(of: 2) {
                var m = Pirc_V1alpha1_UserMessage()
                m.text = "Frage \(i): " + String(repeating: "kurz ", count: i % 5 + 1)
                it.body = .userMessage(m)
            } else {
                var m = Pirc_V1alpha1_AssistantMessage()
                m.messageID = "m\(i)"
                var b = Pirc_V1alpha1_ContentBlock()
                // Gemischte Höhen: eine Zeile bis viele Absätze, mal Code.
                let paragraphs = (0..<(i % 7)).map { _ in words }.joined(separator: "\n\n")
                let code = i % 3 == 0 ? "\n\n```swift\nlet x = \(i)\nprint(x)\n```" : ""
                b.body = .text("Antwort \(i). " + paragraphs + code)
                m.content = [b]
                it.body = .assistantMessage(m)
            }
            h.items.append(it)
        }
        s.chat.apply(history: h, after: nil)
        return (client, s.id)
    }

    /// Das ScrollView des Verlaufs: das sichtbare mit dem höchsten Inhalt.
    static func transcript(in view: UIView) -> UIScrollView? {
        var best: UIScrollView?
        func walk(_ v: UIView) {
            // Nur eins, das im Fenster steht: Ein eben verlassener Chat kann
            // noch neben dem Bildschirm in der Hierarchie hängen.
            if let s = v as? UIScrollView, let w = s.window, !s.isHidden, s.alpha > 0,
               abs(s.convert(s.bounds, to: w).minX) < 1,
               s.contentSize.height > (best?.contentSize.height ?? 0) {
                best = s
            }
            v.subviews.forEach(walk)
        }
        walk(view)
        return best
    }

    struct Sample: CustomStringConvertible {
        var t: Int
        var gap: Double
        var offset: Double
        var content: Double
        var insetBottom: Double
        var description: String {
            "t=\(t)ms Abstand=\(Int(gap)) Versatz=\(Int(offset)) Inhalt=\(Int(content)) InsetUnten=\(Int(insetBottom))"
        }
    }

    /// Abstand des Versatzes zum größten möglichen (das echte Ende über dem
    /// Eingabefeld), alle 20 ms für `ms`; jede Änderung kommt in die Liste.
    /// Kein `layoutIfNeeded`: Das zöge das Layout vor den Push-Übergang, und
    /// der Fehler zeigte sich nicht.
    static func watch(_ window: UIWindow, ms: Int) async throws -> [Sample] {
        var samples: [Sample] = []
        var t = 0
        while t <= ms {
            if let s = transcript(in: window) {
                let maxOffset = s.contentSize.height + s.adjustedContentInset.bottom - s.bounds.height
                let sample = Sample(t: t, gap: maxOffset - s.contentOffset.y, offset: s.contentOffset.y,
                                    content: s.contentSize.height, insetBottom: s.adjustedContentInset.bottom)
                if let last = samples.last, abs(last.gap - sample.gap) < 0.5,
                   abs(last.content - sample.content) < 0.5, abs(last.insetBottom - sample.insetBottom) < 0.5 {
                } else {
                    samples.append(sample)
                }
            }
            try await Task.sleep(for: .milliseconds(20))
            t += 20
        }
        return samples
    }

    /// Wie ein Ziehen mit dem Finger: Die Delegate-Aufrufe drumherum melden
    /// SwiftUI die Phase (erst dann folgt der Chat nicht mehr), das Ende
    /// des Ziehens bringt sie zur Ruhe, und der Chat merkt die Lesestelle.
    static func drag(_ scroll: UIScrollView, to y: CGFloat) async throws {
        scroll.delegate?.scrollViewWillBeginDragging?(scroll)
        scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
        scroll.delegate?.scrollViewDidScroll?(scroll)
        // Den Finger kurz halten: Bis dahin hat SwiftUI neu gebaut, wie beim
        // echten Ziehen vor dem Loslassen.
        try await Task.sleep(for: .milliseconds(150))
        var target = scroll.contentOffset
        scroll.delegate?.scrollViewWillEndDragging?(scroll, withVelocity: .zero, targetContentOffset: &target)
        scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: false)
    }

    /// Ein Fenster mit Liste und Chat, wie in der App.
    static func show(_ client: PiClient, nav: Nav, spots: ReadingSpots) async throws -> UIWindow {
        // Läuft der Test als erster, ist die Szene der Host-App noch nicht da.
        var windowScene: UIWindowScene? { UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first }
        for _ in 0..<100 where windowScene == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        let scene = try #require(windowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Host(nav: nav, client: client)
            .environment(client)
            .environment(DraftStore())
            .environment(ReadMarks())
            .environment(CompactionTimes())
            .environment(PiSettings())
            .environment(spots))
        window.makeKeyAndVisible()
        return window
    }

    /// Vor dem Fix (30 Einträge, ab dem zweiten Öffnen): 290 Punkte vor dem
    /// Ende, dauerhaft. Das erste Öffnen ging, weil sich dabei noch die
    /// sichtbare Höhe änderte und der Anker das Ende nachzog.
    @Test(arguments: [30, 60, 200])
    func wiederOeffnenStehtAmEnde(items: Int) async throws {
        let (client, id) = try Self.client(items: items)
        let nav = Nav()
        let spots = ReadingSpots()
        let window = try await Self.show(client, nav: nav, spots: spots)
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(300))

        for round in 0..<3 {
            // Wie ein Tipp in der Liste: mit Push-Animation.
            nav.selection = id
            let samples = try await Self.watch(window, ms: 1200)
            let end = try #require(samples.last)
            #expect(abs(end.gap) < 1, "\(items) Einträge, Öffnen #\(round + 1): \(samples)")
            nav.selection = nil
            try await Task.sleep(for: .milliseconds(800))
            #expect(spots[id] == nil, "am Ende verlassen: keine Lesestelle")
        }
    }

    /// Mitten im Verlauf verlassen (`at`: Anteil der Inhaltshöhe, 0 ganz
    /// oben, der weiteste Rückweg): Beim Zurückkehren steht dieselbe Zeile
    /// oben, auf 2 Punkte genau, auch nach 1,2 s; mit `newTurns` kamen
    /// inzwischen neue Einträge, die nicht ans Ende ziehen dürfen.
    @Test(arguments: [(30, 0, 0.45), (60, 0, 0.45), (200, 0, 0.45), (60, 3, 0.45), (200, 3, 0.45), (200, 0, 0)])
    func wiederOeffnenAnDerLesestelle(items: Int, newTurns: Int, at: Double) async throws {
        let (client, id) = try Self.client(items: items)
        let session = try #require(client.sessions[id])
        let nav = Nav()
        let spots = ReadingSpots()
        let window = try await Self.show(client, nav: nav, spots: spots)
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(300))

        nav.selection = id
        try await Task.sleep(for: .milliseconds(1200))
        // Wie nach dem Hochscrollen: etwa in die Mitte, mitten in eine Zeile.
        let scroll = try #require(Self.transcript(in: window))
        try await Self.drag(scroll, to: (scroll.contentSize.height * at).rounded())
        try await Task.sleep(for: .milliseconds(500))
        nav.selection = nil
        try await Task.sleep(for: .milliseconds(800))
        let spot = try #require(spots[id], "mitten im Verlauf verlassen: Lesestelle gemerkt")

        for turn in 0..<newTurns {
            for item in Self.turn(turn) { session.chat.apply(item) }
        }

        for round in 0..<2 {
            nav.selection = id
            let samples = try await Self.watch(window, ms: 1200)
            let end = try #require(samples.last)
            // Nicht ans Ende gezogen …
            #expect(end.gap > 200, "\(items) Einträge, Öffnen #\(round + 1): \(samples)")
            // … sondern an derselben Stelle. Gemessen vom Chat selbst: ein
            // Ziehen ohne Weg merkt die Stelle neu.
            let now = try #require(Self.transcript(in: window))
            spots[id] = nil
            try await Self.drag(now, to: now.contentOffset.y)
            try await Task.sleep(for: .milliseconds(100))
            let again = try #require(spots[id])
            nav.selection = nil
            try await Task.sleep(for: .milliseconds(800))
            #expect(again.rowID == spot.rowID, "\(items)/\(newTurns)/\(at) #\(round + 1): \(spot) → \(again)")
            #expect(abs(again.offset - spot.offset) < 2, "\(items)/\(newTurns)/\(at) #\(round + 1): \(spot) → \(again)")
        }
    }

    /// Wiedergeöffnet an der Lesestelle, dann kommen bei offenem Chat neue
    /// Einträge, und die App geht in den Hintergrund und zurück: Die
    /// Lesestelle bleibt. Wiedergeöffnet am Ende: Neue Einträge ziehen mit.
    @Test(arguments: [60, 200])
    func offenNachDemWiederoeffnen(items: Int) async throws {
        let (client, id) = try Self.client(items: items)
        let session = try #require(client.sessions[id])
        let nav = Nav()
        let spots = ReadingSpots()
        let window = try await Self.show(client, nav: nav, spots: spots)
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(300))

        // Am Ende verlassen, wieder öffnen, neue Einträge: folgt.
        nav.selection = id
        try await Task.sleep(for: .milliseconds(1200))
        nav.selection = nil
        try await Task.sleep(for: .milliseconds(800))
        nav.selection = id
        try await Task.sleep(for: .milliseconds(1200))
        for item in Self.turn(100) { session.chat.apply(item) }
        try await Task.sleep(for: .milliseconds(800))
        let following = try #require(try await Self.watch(window, ms: 200).last)
        #expect(abs(following.gap) < 1, "am Ende, neue Einträge: \(following)")

        // Mitten im Verlauf verlassen, wieder öffnen.
        let scroll = try #require(Self.transcript(in: window))
        try await Self.drag(scroll, to: (scroll.contentSize.height * 0.45).rounded())
        try await Task.sleep(for: .milliseconds(500))
        nav.selection = nil
        try await Task.sleep(for: .milliseconds(800))
        let spot = try #require(spots[id])
        nav.selection = id
        try await Task.sleep(for: .milliseconds(1200))

        // Bei offenem Chat: neue Einträge, Hintergrund und zurück.
        for turn in 0..<3 {
            for item in Self.turn(200 + turn) { session.chat.apply(item) }
            try await Task.sleep(for: .milliseconds(300))
        }
        nav.phase = .background
        try await Task.sleep(for: .milliseconds(300))
        nav.phase = .active
        try await Task.sleep(for: .milliseconds(1500))

        let end = try #require(try await Self.watch(window, ms: 200).last)
        #expect(end.gap > 200, "an der Lesestelle, nicht am Ende: \(end)")
        let now = try #require(Self.transcript(in: window))
        spots[id] = nil
        try await Self.drag(now, to: now.contentOffset.y)
        try await Task.sleep(for: .milliseconds(100))
        let again = try #require(spots[id])
        #expect(again.rowID == spot.rowID, "\(items): \(spot) → \(again)")
        #expect(abs(again.offset - spot.offset) < 2, "\(items): \(spot) → \(again)")
    }

    /// Der Weiß-Wächter sieht eine frisch gemessene Zeile im Bild; eine alte
    /// Messung (Zeile seit Durchgängen nicht gemessen) zählt nicht.
    @Test func zeileImBild() {
        let layout = TranscriptLayout()
        layout.visibleTop = 1000
        layout.viewHeight = 600
        layout.measured("a", ReadingSpot.Span(minY: 1200, maxY: 1300))
        #expect(layout.rowInView)
        layout.pass += 3
        #expect(!layout.rowInView)
        layout.measured("b", ReadingSpot.Span(minY: 3000, maxY: 3100))
        #expect(!layout.rowInView)
        layout.measured("c", ReadingSpot.Span(minY: 900, maxY: 1001))
        #expect(layout.rowInView)
    }
}
