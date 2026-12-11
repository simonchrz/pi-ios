import Foundation

/// Teilt langen Text in Stücke, die einzeln gezeichnet werden. Ein SwiftUI-
/// `Text` mit eigenem Renderer zeichnet in eine einzige Fläche; ist er
/// höher als einige tausend Punkte, bleibt sie leer: ein aufgeklappter
/// Gedanke mit 26 000 Zeichen (11.12.) oder 200 Zeilen Tool-Ausgabe zeigten
/// nur grauen Hintergrund.
///
/// Geteilt wird an Zeilenumbrüchen; der Umbruch an der Grenze gehört zu
/// keinem Stück, so stehen die Stücke untereinander wie vorher die Zeilen.
/// Eine einzelne zu lange Zeile wird nach einem Leerzeichen geteilt, ohne
/// Leerzeichen hart.
public enum TextChunks {
    public static let maxCharacters = 1500
    public static let maxLines = 60

    /// Die Stücke als Bereiche in Zeichen (`Character`) von `text`. Zwischen
    /// zwei Bereichen liegt nichts oder genau ein Zeilenumbruch.
    public static func ranges(in text: String, maxCharacters: Int = maxCharacters,
                              maxLines: Int = maxLines) -> [Range<Int>] {
        let chars = Array(text)
        let n = chars.count
        var out: [Range<Int>] = []
        var start = 0
        while true {
            var lines = 1
            var lastBreak: Int?
            var lastSpace: Int?
            var cut: (end: Int, next: Int)?
            var i = start
            while i < n {
                if i - start >= maxCharacters {
                    if let b = lastBreak { cut = (b, b + 1) }
                    else if let s = lastSpace { cut = (s + 1, s + 1) }
                    else { cut = (i, i) }
                    break
                }
                if chars[i] == "\n" {
                    if lines >= maxLines { cut = (i, i + 1); break }
                    lines += 1
                    lastBreak = i
                } else if chars[i] == " " {
                    lastSpace = i
                }
                i += 1
            }
            guard let c = cut else {
                out.append(start..<n)
                return out
            }
            out.append(start..<c.end)
            start = c.next
        }
    }
}
