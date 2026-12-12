import Foundation

/// Ein Unified-Diff im Verlauf: Dateiköpfe fliegen raus, jede Zeile bekommt
/// eine Art, nach der die View färbt und unterlegt. Die Regel liegt hier
/// statt in der View, damit Tests sie ohne SwiftUI prüfen können.
public enum DiffLines {
    public enum Kind: Equatable, Sendable {
        case context
        case added
        case removed
        /// Die Kopfzeile (`@@ … @@`).
        case hunk
    }

    public struct Line: Equatable, Sendable {
        public let text: String
        public let kind: Kind
    }

    /// Die angezeigten Zeilen eines Diff-Strings, ohne `---`/`+++`/`Index:`/
    /// `diff `-Köpfe.
    public static func lines(of diff: String) -> [Line] {
        diff.split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
            .filter { !$0.hasPrefix("---") && !$0.hasPrefix("+++") && !$0.hasPrefix("Index:") && !$0.hasPrefix("diff ") }
            .map { line in
                let kind: Kind
                if line.hasPrefix("@@") { kind = .hunk }
                else if line.hasPrefix("+") { kind = .added }
                else if line.hasPrefix("-") { kind = .removed }
                else { kind = .context }
                return Line(text: line, kind: kind)
            }
    }
}