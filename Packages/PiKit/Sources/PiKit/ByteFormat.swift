import Foundation

/// Byte-Angaben einheitlich in der App: binäre Einheiten (KB, MB, GB),
/// lokalisiert. Vorher gab es drei Varianten: `ByteCountFormatter` mit
/// `.binary`, mit `.file` und eine handgebaute „x,x MB“-Funktion.
public enum ByteFormat {
    public static func string(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .binary)
    }
}
