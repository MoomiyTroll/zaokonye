import AppKit
import CoreText
import ImageIO
import SnowCore
import UniformTypeIdentifiers

/// Анимированный GIF через ImageIO: кадры добавляются по одному, файл зациклен.
final class GIFWriter {
    private let destination: CGImageDestination
    private(set) var frameCount = 0
    let url: URL
    private let capacity: Int

    init?(url: URL, expectedFrames: Int) {
        // ImageIO drops the whole file when more frames arrive than were declared; fewer are fine.
        // With snow the screen changes all the time, so a frame or two over the plan is the usual case.
        capacity = max(1, expectedFrames) * 2
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString,
                                                                capacity, nil) else { return nil }
        self.destination = destination
        self.url = url
        let properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary
        CGImageDestinationSetProperties(destination, properties)
    }

    /// `delay` — сколько секунд показывать кадр. GIF хранит сотые доли, меньше 0,02 браузеры не уважают.
    func add(_ image: CGImage, delay: Double) {
        guard frameCount < capacity else { return }
        let seconds = min(1, max(0.02, delay))
        let properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: seconds,
                                                          kCGImagePropertyGIFUnclampedDelayTime: seconds]] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        frameCount += 1
    }

    func finish() -> Bool {
        frameCount > 0 && CGImageDestinationFinalize(destination)
    }
}

enum CaptureMedia {
    /// ~/Desktop/Заоконье-2026-11-10 в 16.42.07.png — как называет снимки сама macOS, без двоеточий.
    static func desktopURL(extension ext: String, date: Date = Date()) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = T("yyyy-MM-dd 'в' HH.mm.ss", "yyyy-MM-dd 'at' HH.mm.ss")
        let folder = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desktop")
        let name = T("Заоконье", "Zaokonye")
        var url = folder.appendingPathComponent("\(name)-\(formatter.string(from: date)).\(ext)")
        var index = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(name)-\(formatter.string(from: date)) \(index).\(ext)")
            index += 1
        }
        return url
    }

    /// Перерисовывает кадр в заданную ширину и ставит подпись «Заоконье» в правый нижний угол.
    /// `maxWidth == nil` — без масштабирования.
    static func compose(_ image: CGImage, maxWidth: Int? = nil) -> CGImage? {
        var width = image.width, height = image.height
        if let maxWidth, width > maxWidth {
            height = Int((Double(height) * Double(maxWidth) / Double(width)).rounded())
            width = maxWidth
        }
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        drawWatermark(in: context, width: width, height: height)
        return context.makeImage()
    }

    static func drawWatermark(in context: CGContext, width: Int, height: Int) {
        let size = max(11, min(30, CGFloat(width) / 78))
        let font = NSFont.systemFont(ofSize: size, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(white: 1, alpha: 0.84),
            .kern: size * 0.02
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: T("Заоконье", "Zaokonye"), attributes: attributes))
        let bounds = CTLineGetImageBounds(line, context)
        let margin = size * 0.9
        let origin = CGPoint(x: CGFloat(width) - bounds.width - margin - bounds.minX, y: margin - bounds.minY)
        context.saveGState()
        // Мягкая тень, чтобы подпись читалась и на снегу, и на светлых обоях.
        context.setShadow(offset: CGSize(width: 0, height: -size * 0.06), blur: size * 0.45,
                          color: NSColor(calibratedRed: 0.03, green: 0.05, blue: 0.16, alpha: 0.55).cgColor)
        context.textPosition = origin
        CTLineDraw(line, context)
        context.restoreGState()
    }

    static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// Кладёт PNG в буфер обмена (и TIFF — для старых приложений).
    static func copyToPasteboard(png: Data, image: CGImage) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.declareTypes([.png, .tiff], owner: nil)
        pasteboard.setData(png, forType: .png)
        if let tiff = NSBitmapImageRep(cgImage: image).tiffRepresentation { pasteboard.setData(tiff, forType: .tiff) }
    }
}
