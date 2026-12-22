import AppKit
import CoreMedia
import ScreenCaptureKit
import SnowCore
import VideoToolbox

enum CaptureKind: Equatable { case photo, gif }

enum CaptureFailure: LocalizedError {
    case permission, noDisplay, encode, write
    var errorDescription: String? {
        switch self {
        case .permission: return T("Нужен доступ к записи экрана", "Screen Recording access is needed")
        case .noDisplay: return T("Не нашёлся экран для снимка", "No display to capture")
        case .encode: return T("Не удалось собрать картинку", "Could not assemble the picture")
        case .write: return T("Не удалось сохранить файл на рабочий стол", "Could not save the file to the Desktop")
        }
    }
}

/// Заголовок окна снега из DesktopOverlay.
private let overlayWindowTitle = "Zaokonye Snow Overlay"

/// Снимок и гифка экрана вместе со снегом через ScreenCaptureKit.
@MainActor
final class ScreenCapture {
    nonisolated static let gifSeconds = 5.0
    nonisolated static let gifFPS = 15
    nonisolated static let gifMaxWidth = 1280

    private let store: SettingsStore
    private let toast = Toast()
    private var recorder: GIFRecorder?

    init(store: SettingsStore) {
        self.store = store
        store.screenRecordingNeeded = false
    }

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    static func openPrivacySettings() {
        let link = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }

    func start(_ kind: CaptureKind) {
        guard store.capturing == nil else {
            // Повторное ⌃⌥⌘G во время записи — закончить раньше.
            if kind == .gif, store.capturing == .gif { recorder?.finishEarly() }
            return
        }
        guard Self.hasPermission else {
            store.screenRecordingNeeded = true
            // Первый раз система сама покажет запрос; дальше — только через Настройки.
            _ = CGRequestScreenCaptureAccess()
            toast.show(symbol: "lock.shield", title: T("Нужен доступ к записи экрана", "Screen Recording access is needed"),
                       detail: T("Настройки › Конфиденциальность › Запись экрана", "Settings › Privacy & Security › Screen Recording"),
                       actionTitle: T("Открыть", "Open"), action: { Self.openPrivacySettings() }, duration: 4)
            return
        }
        store.screenRecordingNeeded = false
        store.capturing = kind
        let screen = Self.screenUnderMouse()
        Task { @MainActor in
            do {
                switch kind {
                case .photo: try await self.photo(screen: screen)
                case .gif: try await self.gif(screen: screen)
                }
            } catch {
                self.fail(error)
            }
            self.store.capturing = nil
            self.recorder = nil
        }
    }

    // MARK: Photo

    private func photo(screen: NSScreen) async throws {
        let (filter, display) = try await Self.filter(for: screen)
        let configuration = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        configuration.width = Int(CGFloat(display.width) * scale)
        configuration.height = Int(CGFloat(display.height) * scale)
        configuration.showsCursor = false
        configuration.captureResolution = .best
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        let raw = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        guard let image = CaptureMedia.compose(raw), let png = CaptureMedia.pngData(image) else { throw CaptureFailure.encode }
        let url = CaptureMedia.desktopURL(extension: "png")
        do { try png.write(to: url, options: .atomic) } catch { throw CaptureFailure.write }
        CaptureMedia.copyToPasteboard(png: png, image: image)
        NSSound(named: "Grab")?.play()
        toast.show(symbol: "camera.fill", title: T("Снимок на рабочем столе", "Photo saved to the Desktop"), detail: T("И в буфере обмена — можно вставлять", "And copied, ready to paste"),
                   actionTitle: T("Показать", "Show"), action: { NSWorkspace.shared.activateFileViewerSelecting([url]) })
    }

    // MARK: GIF

    private func gif(screen: NSScreen) async throws {
        let (filter, display) = try await Self.filter(for: screen)
        let url = CaptureMedia.desktopURL(extension: "gif")
        let width = min(Self.gifMaxWidth, Int(CGFloat(display.width) * screen.backingScaleFactor))
        let height = Int((Double(width) * Double(display.height) / Double(max(1, display.width))).rounded())
        guard let writer = GIFWriter(url: url, expectedFrames: Int(Self.gifSeconds) * Self.gifFPS) else { throw CaptureFailure.write }
        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(Self.gifFPS))
        configuration.queueDepth = 5
        configuration.showsCursor = false
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        let recorder = GIFRecorder(writer: writer, seconds: Self.gifSeconds)
        self.recorder = recorder
        toast.showProgress(symbol: "record.circle", title: T("Пишу гифку…", "Recording a GIF…"), seconds: Self.gifSeconds)
        let frames = try await recorder.record(filter: filter, configuration: configuration)
        toast.hide()
        guard frames > 0 else { try? FileManager.default.removeItem(at: url); throw CaptureFailure.encode }
        toast.show(symbol: "sparkles.rectangle.stack.fill", title: T("Гифка на рабочем столе", "GIF saved to the Desktop"),
                   detail: T("\(frames) кадров, \(width)×\(height)", "\(frames) frames, \(width)×\(height)"),
                   actionTitle: T("Показать", "Show"), action: { NSWorkspace.shared.activateFileViewerSelecting([url]) })
    }

    // MARK: Helpers

    private func fail(_ error: Error) {
        toast.hide()
        let declined = (error as NSError).domain == SCStreamErrorDomain
            && (error as NSError).code == SCStreamError.userDeclined.rawValue
        if declined || (error as? CaptureFailure) == .permission || !Self.hasPermission {
            store.screenRecordingNeeded = true
            toast.show(symbol: "lock.shield", title: T("Нужен доступ к записи экрана", "Screen Recording access is needed"),
                       detail: T("Настройки › Конфиденциальность › Запись экрана", "Settings › Privacy & Security › Screen Recording"),
                       actionTitle: T("Открыть", "Open"), action: { Self.openPrivacySettings() }, duration: 4)
        } else {
            toast.show(symbol: "exclamationmark.triangle.fill", title: T("Не получилось", "Something went wrong"),
                       detail: error.localizedDescription, duration: 3)
        }
    }

    private static func screenUnderMouse() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    /// Экран целиком, со снегом и снежным шаром, но без панели настроек и всплывашек приложения.
    private static func filter(for screen: NSScreen) async throws -> (SCContentFilter, SCDisplay) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        guard let display = content.displays.first(where: { $0.displayID == number?.uint32Value }) ?? content.displays.first
        else { throw CaptureFailure.noDisplay }
        let pid = ProcessInfo.processInfo.processIdentifier
        // Наше приложение исключено целиком (и окна, что появятся во время записи), кроме снега и снежного шара.
        let ownApps = content.applications.filter { $0.processID == pid }
        let keep: Set<String> = [overlayWindowTitle, SnowGlobeWindow.windowTitle]
        let kept = content.windows.filter { $0.owningApplication?.processID == pid && keep.contains($0.title ?? "") }
        return (SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: kept), display)
    }
}

/// Пишет поток кадров в GIF. Кадры приходят на своей очереди; задержка кадра — до прихода следующего,
/// поэтому паузы, когда экран не меняется, тоже попадают в ролик честно.
final class GIFRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let writer: GIFWriter
    private let seconds: Double
    private let queue = DispatchQueue(label: "io.github.moomiytroll.zaokonye.gif", qos: .userInitiated)
    private var stream: SCStream?
    private var pending: (image: CGImage, time: Double)?
    private var firstTime: Double?
    private var finished = false
    private var continuation: CheckedContinuation<Int, Error>?

    init(writer: GIFWriter, seconds: Double) {
        self.writer = writer; self.seconds = seconds
    }

    func record(filter: SCContentFilter, configuration: SCStreamConfiguration) async throws -> Int {
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        queue.sync { self.stream = stream }
        try await stream.startCapture()
        // A second ⌃⌥⌘G may have arrived while the stream was starting: complete() then ran with
        // nothing to stop, so stop the freshly started stream here instead of leaking it.
        if queue.sync(execute: { self.finished }) { try? await stream.stopCapture() }
        // Страховка: если кадры не идут (экран стоит), всё равно закончить вовремя.
        queue.asyncAfter(deadline: .now() + seconds + 0.6) { [weak self] in self?.complete(error: nil) }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if self.finished { continuation.resume(returning: self.writer.frameCount) } else { self.continuation = continuation }
            }
        }
    }

    func finishEarly() { queue.async { self.complete(error: nil) } }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !finished, sampleBuffer.isValid, Self.isComplete(sampleBuffer),
              let pixels = sampleBuffer.imageBuffer else { return }
        let time = sampleBuffer.presentationTimeStamp.seconds
        var raw: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &raw)
        guard let raw, let frame = CaptureMedia.compose(raw, maxWidth: ScreenCapture.gifMaxWidth) else { return }
        let start = firstTime ?? time
        firstTime = start
        if let pending { writer.add(pending.image, delay: time - pending.time) }
        pending = (frame, time)
        if time - start >= seconds { complete(error: nil) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { self.complete(error: error) }
    }

    /// Только на `queue`.
    private func complete(error: Error?) {
        guard !finished else { return }
        finished = true
        if let pending { writer.add(pending.image, delay: 1.0 / Double(ScreenCapture.gifFPS)) }
        pending = nil
        let stream = self.stream
        self.stream = nil
        stream?.stopCapture { _ in }
        let count = writer.frameCount
        let ok = writer.finish()
        if let error, count == 0 {
            continuation?.resume(throwing: error)
        } else if !ok {
            continuation?.resume(throwing: CaptureFailure.encode)
        } else {
            continuation?.resume(returning: count)
        }
        continuation = nil
    }

    private static func isComplete(_ buffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }
}
