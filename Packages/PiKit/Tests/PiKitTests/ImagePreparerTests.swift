import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PiKit

@Suite struct ImagePreparerTests {
    /// Ein Testbild mit Rauschen, damit JPEG nicht beliebig klein wird.
    static func image(width: Int, height: Int, alpha: Bool = false, type: UTType = .png) -> Data {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)!
        var rng = SystemRandomNumberGenerator()
        let tile = 8
        for y in stride(from: 0, to: height, by: tile) {
            for x in stride(from: 0, to: width, by: tile) {
                ctx.setFillColor(red: .random(in: 0...1, using: &rng), green: .random(in: 0...1, using: &rng),
                                 blue: .random(in: 0...1, using: &rng), alpha: alpha ? 0.5 : 1)
                ctx.fill(CGRect(x: x, y: y, width: tile, height: tile))
            }
        }
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    @Test func scalesLongestSideTo2000AsJPEG() throws {
        let prepared = try ImagePreparer.prepare([Self.image(width: 3000, height: 1500)], limit: 50 << 20)
        let image = try #require(prepared.first)
        #expect(image.mimeType == "image/jpeg")
        #expect(image.pixelWidth == 2000)
        #expect(image.pixelHeight == 1000)
        #expect(image.data.starts(with: [0xFF, 0xD8]))
    }

    @Test func noImagesNeedNoRoom() throws {
        // Auch ohne Platz (langer Text): keine Bilder, kein Fehler.
        #expect(try ImagePreparer.prepare([], limit: 0).isEmpty)
    }

    @Test func keepsSmallImagesSmall() throws {
        let image = try #require(try ImagePreparer.prepare([Self.image(width: 400, height: 300)], limit: 50 << 20).first)
        #expect(image.pixelWidth == 400)
        #expect(image.pixelHeight == 300)
    }

    @Test func transparentImagesStayPNG() throws {
        let image = try #require(try ImagePreparer.prepare([Self.image(width: 300, height: 300, alpha: true)], limit: 50 << 20).first)
        #expect(image.mimeType == "image/png")
        #expect(image.data.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }

    @Test func shrinksFurtherToFitLimit() throws {
        let originals = [Self.image(width: 3000, height: 3000), Self.image(width: 3000, height: 3000)]
        let best = try ImagePreparer.prepare(originals, limit: 50 << 20)
        let bestSize = best.reduce(0) { $0 + $1.data.count }
        let fitted = try ImagePreparer.prepare(originals, limit: bestSize - 1)
        #expect(fitted.reduce(0) { $0 + $1.data.count } <= bestSize - 1)
        #expect(fitted[0].pixelWidth < 2000)
    }

    @Test func refusesWhenNothingFits() {
        #expect(throws: ImagePreparationError.self) {
            try ImagePreparer.prepare([Self.image(width: 1000, height: 1000)], limit: 1000)
        }
    }

    @Test func refusesNonImages() {
        #expect(throws: ImagePreparationError.unreadable) {
            try ImagePreparer.prepare([Data("kein Bild".utf8)], limit: 1 << 20)
        }
    }
}
