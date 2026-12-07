import Foundation
import Testing
@testable import PiKit

@Suite struct FolderTreeTests {
    let home = "/Users/simon"

    func use(_ path: String, _ t: TimeInterval? = nil) -> FolderUse {
        FolderUse(path: path, lastUsed: t.map { Date(timeIntervalSince1970: $0) })
    }

    func find(_ path: String, in nodes: [FolderNode]) -> FolderNode? {
        for n in nodes {
            if n.path == path { return n }
            if let hit = find(path, in: n.children) { return hit }
        }
        return nil
    }

    @Test func normalizesPaths() {
        #expect(FolderTree.normalize("/Users/simon/src/app/", home: home) == "/Users/simon/src/app")
        #expect(FolderTree.normalize("/Users//simon///src", home: home) == "/Users/simon/src")
        #expect(FolderTree.normalize("~/src/./app/../web", home: home) == "/Users/simon/src/web")
        #expect(FolderTree.normalize("~", home: home) == "/Users/simon")
        #expect(FolderTree.normalize(" /tmp/x \n", home: home) == "/tmp/x")
        #expect(FolderTree.normalize("/", home: home) == "/")
        #expect(FolderTree.normalize("src/app", home: home) == nil)
        #expect(FolderTree.normalize("~/x", home: nil) == nil)
    }

    @Test func infersHomeFromMostPaths() {
        #expect(FolderTree.inferHome(["/Users/simon/a", "/Users/simon/b", "/Users/gast/c", "/opt/x"]) == "/Users/simon")
        #expect(FolderTree.inferHome(["/home/pi/src"]) == "/home/pi")
        #expect(FolderTree.inferHome(["/opt/x"]) == nil)
    }

    @Test func buildsHomeTreeWithParents() throws {
        let roots = FolderTree.build([use("/Users/simon/src/app", 10), use("/Users/simon/src/web", 20)], home: home)
        #expect(roots.map(\.name) == ["~"])
        let homeNode = roots[0]
        #expect(homeNode.displayPath == "~")
        #expect(!homeNode.hadSessions)
        let src = try #require(homeNode.children.first)
        #expect(src.name == "src")
        #expect(src.displayPath == "~/src")
        #expect(!src.hadSessions)
        // Zuletzt benutzte zuerst.
        #expect(src.children.map(\.name) == ["web", "app"])
        #expect(src.children.allSatisfy { $0.hadSessions })
        #expect(src.lastUsed == Date(timeIntervalSince1970: 20))
    }

    @Test func mergesDuplicatesAndSpellings() throws {
        let roots = FolderTree.build([
            use("/Users/simon/src/app", 5),
            use("/Users/simon/src/app/", 9),
            use("~/src/app", 7),
            use("/Users//simon/src/app", nil),
        ], home: home)
        let app = try #require(find("/Users/simon/src/app", in: roots))
        #expect(app.hadSessions)
        #expect(app.lastUsed == Date(timeIntervalSince1970: 9))
        #expect(roots[0].children.count == 1)
        #expect(roots[0].children[0].children.count == 1)
    }

    @Test func foldersOutsideHomeGoUnderSlash() throws {
        let roots = FolderTree.build([use("/Users/simon/src", 1), use("/opt/tools/x", 2), use("/Users/gast/y", 3)], home: home)
        #expect(roots.map(\.name) == ["~", "/"])
        let slash = roots[1]
        #expect(slash.displayPath == "/")
        // /Users erscheint nur wegen /Users/gast, und darunter nicht der Home-Ordner.
        let users = try #require(slash.children.first { $0.name == "Users" })
        #expect(users.children.map(\.name) == ["gast"])
        #expect(find("/opt/tools/x", in: roots)?.displayPath == "/opt/tools/x")
    }

    @Test func homeItselfCanHaveSessions() {
        let roots = FolderTree.build([use("/Users/simon", 1)], home: home)
        #expect(roots.count == 1)
        #expect(roots[0].hadSessions)
        #expect(roots[0].children.isEmpty)
    }

    @Test func unusedFoldersSortAlphabetically() {
        let roots = FolderTree.build([use("/Users/simon/b/x"), use("/Users/simon/a/x"), use("/Users/simon/C/x")], home: home)
        #expect(roots[0].children.map(\.name) == ["a", "b", "C"])
    }

    @Test func withoutHomeEverythingIsUnderSlash() {
        let roots = FolderTree.build([use("/srv/app", 1)], home: nil)
        #expect(roots.map(\.name) == ["/"])
        #expect(roots[0].children.map(\.name) == ["srv"])
    }
}
