import Foundation

/// Wie weit eine Zeit zurückliegt, in eigenen Worten („vor 3 Tagen“,
/// „gestern“). Bündelt den Stil an einer Stelle statt dreimal in den
/// Views (`SessionSheets`, `FolderBrowser`); festes Locale wie `ListTime`,
/// damit die Ausgabe nicht vom Land des Nutzers abhängt.
public enum RelativeTime {
    public static func text(_ date: Date) -> String {
        date.formatted(Date.RelativeFormatStyle(presentation: .named,
                                                locale: Locale(identifier: "de_DE")))
    }
}
