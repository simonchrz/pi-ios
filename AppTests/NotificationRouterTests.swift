import Foundation
import Testing
@testable import pi

/// Absturz vom 09.12.: Der Completion-Handler einer angetippten Mitteilung
/// lief im Cooperative Pool statt auf dem Main Thread, UIKit brach mit
/// SIGABRT ab. `runOnMain` muss Arbeit und Handler auf den Main Thread
/// bringen, auch wenn der Aufruf von woanders kommt.
@Suite struct NotificationRouterTests {
    /// Was `runOnMain` gesehen hat, aufgezeichnet auf dem MainActor.
    @MainActor final class Trace {
        var events: [(String, Bool)] = []
    }

    static func run(from caller: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void) async -> [(String, Bool)] {
        let trace = Trace()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            caller {
                NotificationRouter.runOnMain({
                    // Die Arbeit darf selbst warten (wie das Senden einer Antwort).
                    try? await Task.sleep(for: .milliseconds(10))
                    trace.events.append(("work", pthread_main_np() != 0))
                }, then: {
                    // Bewusst kein MainActor.assumeIsolated: Das bräche den
                    // Test ab, statt ihn rot zu machen.
                    let main = pthread_main_np() != 0
                    Task { @MainActor in
                        trace.events.append(("completion", main))
                        done.resume()
                    }
                })
            }
        }
        return await trace.events
    }

    @Test func completionRunsOnMainFromBackgroundThread() async {
        let events = await Self.run { start in
            DispatchQueue.global(qos: .userInitiated).async { start() }
        }
        #expect(events.map(\.0) == ["work", "completion"])
        #expect(events.allSatisfy { $0.1 }, "nicht auf dem Main Thread: \(events)")
    }

    @Test func completionRunsOnMainFromDetachedTask() async {
        let events = await Self.run { start in
            Task.detached { start() }
        }
        #expect(events.map(\.0) == ["work", "completion"])
        #expect(events.allSatisfy { $0.1 }, "nicht auf dem Main Thread: \(events)")
    }

    @Test func completionRunsOnMainFromMainThread() async {
        let events = await Self.run { start in
            DispatchQueue.main.async { start() }
        }
        #expect(events.map(\.0) == ["work", "completion"])
        #expect(events.allSatisfy { $0.1 }, "nicht auf dem Main Thread: \(events)")
    }
}
