import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Ein Bild, bereit für Prompt.images.
public struct PreparedImage: Equatable, Sendable {
    public var mimeType: String
    public var data: Data
    public var pixelWidth: Int
    public var pixelHeight: Int

    public var chatImage: ChatImage { ChatImage(mimeType: mimeType, data: data) }
}

public enum ImagePreparationError: Error, LocalizedError, Equatable {
    /// Die Daten sind kein lesbares Bild.
    case unreadable
    /// Auch stark verkleinert passen die Bilder nicht in eine Nachricht.
    case tooLarge(bytes: Int, limit: Int)

    public var errorDescription: String? {
        switch self {
        case .unreadable:
            "Ein Bild ließ sich nicht lesen."
        case .tooLarge(let bytes, let limit):
            "Die Bilder sind zusammen zu groß (\(Self.mb(bytes)) statt höchstens \(Self.mb(limit))). Bitte weniger Bilder anhängen."
        }
    }

    private static func mb(_ bytes: Int) -> String {
        (Double(bytes) / 1_048_576).formatted(.number.precision(.fractionLength(1))) + " MB"
    }
}

/// Verkleinert Bilder für einen Prompt: längste Seite höchstens 2000 px,
/// JPEG, oder PNG, wenn das Bild transparent ist. Passen alle zusammen nicht
/// ins Limit, wird stufenweise kleiner und stärker komprimiert.
public enum ImagePreparer {
    public struct Step: Equatable, Sendable {
        public var maxPixelSize: Int
        public var jpegQuality: Double
    }

    /// Von der besten Stufe zur kleinsten.
    public static let steps: [Step] = [
        Step(maxPixelSize: 2000, jpegQuality: 0.8),
        Step(maxPixelSize: 1600, jpegQuality: 0.7),
        Step(maxPixelSize: 1200, jpegQuality: 0.6),
        Step(maxPixelSize: 900, jpegQuality: 0.5),
    ]

    /// Bereitet alle Bilder so vor, dass sie zusammen höchstens `limit` Bytes groß sind.
    public static func prepare(_ originals: [Data], limit: Int) throws -> [PreparedImage] {
        guard !originals.isEmpty else { return [] }
        var smallest = 0
        for step in steps {
            let images = try originals.map { try prepare($0, step: step) }
            let total = images.reduce(0) { $0 + $1.data.count }
            if total <= limit { return images }
            smallest = total
        }
        throw ImagePreparationError.tooLarge(bytes: smallest, limit: limit)
    }

    /// Ein Bild auf einer Stufe. Die Ausrichtung (EXIF) wird dabei angewandt.
    public static func prepare(_ data: Data, step: Step) throws -> PreparedImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0
        else { throw ImagePreparationError.unreadable }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: step.maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ImagePreparationError.unreadable
        }
        let transparent = hasAlpha(image)
        let type = transparent ? UTType.png : UTType.jpeg
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else {
            throw ImagePreparationError.unreadable
        }
        var props: [CFString: Any] = [:]
        if !transparent { props[kCGImageDestinationLossyCompressionQuality] = step.jpegQuality }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ImagePreparationError.unreadable }
        return PreparedImage(mimeType: transparent ? "image/png" : "image/jpeg", data: out as Data,
                             pixelWidth: image.width, pixelHeight: image.height)
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }
}
