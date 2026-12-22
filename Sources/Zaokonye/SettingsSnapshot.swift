import AppKit
import SnowCore
import SwiftUI

/// Диагностика: рисует панель настроек в PNG без строки меню.
/// ImageRenderer не умеет Liquid Glass и Metal, поэтому снимок идёт с запасным стеклом и без снега —
/// этого достаточно, чтобы проверить сетку, отступы и высоту.
enum SettingsSnapshot {
    @MainActor
    static func render(store: SettingsStore, to url: URL, showMore: Bool = false, scale: CGFloat = 2) throws {
        let view = SettingsView(store: store, context: nil, snapshot: true, showMore: showMore)
            .environment(\.forceGlassFallback, true)
            .fixedSize(horizontal: false, vertical: true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        renderer.isOpaque = true
        guard let image = renderer.cgImage else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: T("ImageRenderer не вернул картинку", "ImageRenderer returned no image")])
        }
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: T("Не удалось закодировать PNG", "Could not encode PNG")])
        }
        try png.write(to: url)
    }
}
