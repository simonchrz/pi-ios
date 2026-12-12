import CryptoKit
import UIKit

/// Bilder im Verlauf: einmal in Hintergrund verkleinert, danach aus dem
/// Cache. Pro Render neu zu dekodieren kostet gut 140 ms main thread pro
/// Bild und 46 MB RAM (Messung 12.12., `ImageStripBenchmarkTests`); der
/// Verkleinerte zeichnet in unter 2 ms und liegt mit 2 MB im Cache.
enum ChatImageCache {
    /// Kantenlänge der Verlaufs-Varianten (max. 293 pt bei 3x).
    static let stripPixel = 880
    /// Kantenlänge der Vollbild-Variante (Vollbild-Preview).
    static let largePixel = 2048

    /// Verlaufs-Streifen: zusammen höchstens 64 MB dekodierter Pixel.
    /// `NSCache` ist thread-safe (Apple-Doku); deshalb unsafe-Freigabe.
    nonisolated(unsafe) private static let stripCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    nonisolated(unsafe) private static let largeCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    /// Das Bild für den Verlauf: quadratisch eingepasst, entschlüsselt im
    /// Hintergrund. Beim ersten Mal dauert es (~130 ms für 12 MP), danach
    /// kommt der Treffer aus dem Cache.
    static func thumbnail(_ data: Data) async -> UIImage? {
        await prepare(data, cache: stripCache, pixel: stripPixel)
    }

    /// Das Bild für die Vollbild-Vorschau: mehr Auflösung als der Streifen,
    /// aber gedeckelt statt der vollen 46 MB pro Bild.
    static func large(_ data: Data) async -> UIImage? {
        await prepare(data, cache: largeCache, pixel: largePixel)
    }

    private static func prepare(_ data: Data, cache: NSCache<NSString, UIImage>, pixel: Int) async -> UIImage? {
        let key = Self.key(data) as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let image = UIImage(data: data),
              let small = await image.byPreparingThumbnail(ofSize: CGSize(width: pixel, height: pixel))
        else { return nil }
        let cost = Int(small.size.width * small.size.height * 4)
        cache.setObject(small, forKey: key, cost: max(1, cost))
        return small
    }

    /// Schlüssel über den kompletten Inhalt: der gleiche Pixelinhalt trägt
    /// immer denselben Schlüssel, egal woher die Daten kommen.
    private static func key(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}