import AppKit
import ImageIO
import simd

/// Средний цвет обоев каждого экрана → лёгкий оттенок снега (тени берут цвет обоев, яркость почти 1).
enum WallpaperTint {
    static let neutral = SIMD3<Float>(1, 1, 1)

    /// Оттенок снега для экрана. nil-обои, динамические без превью, ошибки — нейтральный белый.
    static func tint(for screen: NSScreen, dark: Bool) -> SIMD3<Float> {
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen),
              let average = averageColor(of: url, dark: dark) else { return neutral }
        return tint(from: average, dark: dark)
    }

    /// 85–90 % белого + оттенок обоев; насыщенность ограничена, яркость возвращается к ~0,97.
    static func tint(from color: SIMD3<Float>, dark: Bool) -> SIMD3<Float> {
        let luminance = simd_dot(color, SIMD3<Float>(0.2126, 0.7152, 0.0722))
        guard luminance > 0.001 else { return neutral }
        // Только оттенок: нормируем по яркости, ограничиваем насыщенность.
        var hue = color / max(color.max(), 0.001)
        let gray = SIMD3<Float>(repeating: simd_dot(hue, SIMD3<Float>(0.2126, 0.7152, 0.0722)))
        hue = gray + (hue - gray) * 0.85
        let amount: Float = dark ? 0.14 : 0.10
        var result = SIMD3<Float>(repeating: 1) * (1 - amount) + hue * amount
        // Держим яркость у единицы, чтобы снег не серел.
        let resultLuminance = simd_dot(result, SIMD3<Float>(0.2126, 0.7152, 0.0722))
        result *= min(1.2, 0.97 / max(0.5, resultLuminance))
        return simd_clamp(result, SIMD3<Float>(repeating: 0.78), SIMD3<Float>(repeating: 1))
    }

    /// Средний цвет картинки по уменьшенной копии 32 px. HEIC с несколькими кадрами (динамические обои):
    /// светлый/тёмный кадр по режиму системы.
    static func averageColor(of url: URL, dark: Bool) -> SIMD3<Float>? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        let index = count > 1 && dark ? count - 1 : 0
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceThumbnailMaxPixelSize: 32,
                       kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options) else { return nil }
        return averageColor(of: image)
    }

    static func averageColor(of image: CGImage) -> SIMD3<Float>? {
        let width = 16, height = 16
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var sum = SIMD3<Float>(repeating: 0)
        var weight: Float = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Float(pixels[i + 3]) / 255
            guard alpha > 0.01 else { continue }
            sum += SIMD3<Float>(Float(pixels[i]), Float(pixels[i + 1]), Float(pixels[i + 2])) / 255
            weight += alpha
        }
        return weight > 0 ? sum / weight : nil
    }
}
