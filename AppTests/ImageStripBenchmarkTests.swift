import CoreGraphics
import ImageIO
import Foundation
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import pi

/// Misst, was `ImageStrip` pro Render zahlt: volles Dekodieren des Fotos
/// plus Zeichnen in Anzeigegröße (wie SwiftUI es beim Zeichnen tut). Kein
/// Assert auf Zeit — die Zahlen stehen im Test-Log und dienen dem
/// Vergleich von Dekodierungs-Pfaden.
@MainActor
@Suite(.timeLimit(.minutes(3)))
struct ImageStripBenchmarkTests {
    /// Wie viele Bilder einen Chat typisch hat.
    static let count = 4
    /// Anzeigegröße im Verlauf: maxHeight 220 pt bei 4:3, 3x (iPhone 18 Pro).
    static let displayPoints = CGSize(width: 293, height: 220)
    static let displayScale = 3

    /// Ein Foto wie von einem iPhone: 4032×3024, Rauschen (inkompressibel,
    /// wie ein reales Bild; reinweiß würde viel billiger dekodieren).
    static func photoJPEG() -> Data {
        let w = 4032, h = 3024
        var pixels = Data(count: w * h * 3)
        pixels.withUnsafeMutableBytes { buf in
            var random = SystemRandomNumberGenerator()
            var i = 0
            while i < buf.count {
                buf[i] = UInt8.random(in: 0...255, using: &random)
                buf[i + 1] = UInt8.random(in: 0...255, using: &random)
                buf[i + 2] = UInt8.random(in: 0...255, using: &random)
                i += 3
            }
        }
        guard let provider = CGDataProvider(data: pixels as CFData),
              let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 24,
                               bytesPerRow: w * 3, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false,
                               intent: .defaultIntent)
        else { fatalError("Foto ließ sich nicht bauen") }
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cg, nil)
        precondition(CGImageDestinationFinalize(dest))
        return out as Data
    }

    /// Zeichnet `image` in Anzeigegröße — wie beim Zeichnen im Verlauf.
    private static func drawToDisplay(_ image: UIImage) {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = CGFloat(displayScale)
        let renderer = UIGraphicsImageRenderer(size: displayPoints, format: format)
        _ = renderer.image { ctx in
            image.draw(in: CGRect(origin: .zero, size: displayPoints))
        }
    }

    /// Der neue Pfad: erster Aufruf verkleinert im Hintergrund und füllt
    /// den Cache, der zweite ist ein Treffer (Hash + Nachschlagen); gezeichnet
    /// wird pro Render aus `@State`, nicht neu dekodiert.
    @Test func cachePfad() async throws {
        let data = Self.photoJPEG()
        let coldStart = CFAbsoluteTimeGetCurrent()
        _ = try #require(await ChatImageCache.thumbnail(data))
        let cold = CFAbsoluteTimeGetCurrent() - coldStart
        let warmStart = CFAbsoluteTimeGetCurrent()
        let hit = try #require(await ChatImageCache.thumbnail(data))
        let warm = CFAbsoluteTimeGetCurrent() - warmStart
        let drawStart = CFAbsoluteTimeGetCurrent()
        Self.drawToDisplay(hit)
        let draw = CFAbsoluteTimeGetCurrent() - drawStart
        print(String(format: "BENCHMARK cachePfad: %.1f ms einmalig (Hintergrund), %.2f ms Treffer, %.2f ms zeichnen",
                     cold * 1000, warm * 1000, draw * 1000))
    }

    /// Der frühere Pfad von `ImageStrip`: pro Render und Bild volles
    /// `UIImage(data:)` plus Zeichnen.
    @Test func aktuellerPfadDekodiertProRender() throws {
        let data = Self.photoJPEG()
        print("BENCHMARK Foto: \(data.count / 1024) KB, dekodiert \(4032 * 3024 * 4 / 1_048_576) MB RAM pro Bild")
        var total = 0.0
        for _ in 0..<Self.count {
            let start = CFAbsoluteTimeGetCurrent()
            let image = try #require(UIImage(data: data))
            Self.drawToDisplay(image)
            total += CFAbsoluteTimeGetCurrent() - start
        }
        let ms = total * 1000 / Double(Self.count)
        print(String(format: "BENCHMARK aktuellerPfad: %.1f ms pro Bild (Render)", ms))
    }

    /// Einmalig im Hintergrund: verkleinern auf Anzeigegröße (`byPreparingThumbnail`).
    /// So einen Verkleinerten zeichnen subsequent Renders aus dem Cache.
    @Test func einmaligesVerkleinern() async throws {
        let data = Self.photoJPEG()
        let start = CFAbsoluteTimeGetCurrent()
        let image = try #require(UIImage(data: data))
        let small = try #require(await image.byPreparingThumbnail(ofSize: CGSize(width: 293 * 3, height: 220 * 3)))
        let prepare = CFAbsoluteTimeGetCurrent() - start
        let drawStart = CFAbsoluteTimeGetCurrent()
        Self.drawToDisplay(small)
        let draw = CFAbsoluteTimeGetCurrent() - drawStart
        print(String(format: "BENCHMARK einmalig: %.1f ms verkleinern, %.2f ms zeichnen (Cache-Treffer)",
                     prepare * 1000, draw * 1000))
        print("BENCHMARK verkleinert: \(small.size) pt, \(Int(small.size.width) * Int(small.size.height) * 4 / 1_048_576) MB RAM")
    }
}