import AppKit
import AVFoundation
import ScreenCaptureKit
import SnowCore
import SwiftUI
import XCTest
@testable import Zaokonye

/// Real AppKit events go straight into the overlay view of a window that is never shown,
/// so the tests need neither the cursor nor the screen.
@MainActor
final class InteractionTests: XCTestCase {
    private let edge = 400.0
    private var tool: SnowTool = .mitten

    private func stage(_ tool: SnowTool) -> (SnowWorld, SnowInteractionView, NSWindow) {
        self.tool = tool
        let world = SnowWorld(width: 1440, height: 900)
        world.setSurfaces(SurfaceResolver.resolve(windows: [WindowFrame(id: 1, rect: Rect(x: 200, y: edge, width: 900, height: 300))],
                                                  width: 1440, height: 900))
        world.seedSnow(depth: 18)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: .borderless,
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let view = SnowInteractionView(frame: NSRect(x: 0, y: 0, width: 1440, height: 900), device: nil)
        view.isPaused = true; view.enableSetNeedsDisplay = false
        view.world = world
        view.tool = { [unowned self] in self.tool }
        window.contentView = view
        return (world, view, window)
    }

    private var clock = 100.0
    private func send(_ type: NSEvent.EventType, _ x: Double, _ y: Double, to view: SnowInteractionView) {
        clock += 0.016
        let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 900 - y), modifierFlags: [], timestamp: clock,
                                       windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        default: view.mouseUp(with: event)
        }
    }

    private func depth(_ world: SnowWorld, _ x: Double) -> Double { edge - (world.surfaces.first { $0.geometry.id == 1 }?.height(at: x) ?? edge) }

    // MARK: Tools

    func testMittenAndShovelLeaveEveryClickToTheWindowBelow() {
        for tool in [SnowTool.mitten, .shovel] {
            let (world, view, _) = stage(tool)
            for x in stride(from: 0.0, through: 1440, by: 20) {
                for y in stride(from: 0.0, through: 900, by: 10) { XCTAssertFalse(world.hitTest(Point(x, y), tool: tool)) }
            }
            send(.leftMouseDown, 600, edge - 8, to: view)
            send(.leftMouseUp, 600, edge - 8, to: view)
            XCTAssertTrue(world.balls.isEmpty)
        }
    }

    func testMittenAndShovelSweepTheDrift() {
        for tool in [SnowTool.mitten, .shovel] {
            let (world, _, _) = stage(tool)
            let before = depth(world, 600)
            for x in stride(from: 540.0, through: 660, by: 6) { world.brush(at: Point(x, edge - 6), tool: tool, velocity: Point(600, 0)) }
            XCTAssertLessThan(depth(world, 600), before * 0.7, "\(tool)")
            XCTAssertGreaterThan(depth(world, 1000), 10, "The far end of the drift stays")
        }
    }

    func testSnowballIsRolledAndThrown() throws {
        let (world, view, _) = stage(.snowball)
        XCTAssertTrue(world.hitTest(Point(500, edge - 6), tool: .snowball))
        XCTAssertFalse(world.hitTest(Point(500, edge + 120), tool: .snowball), "Clicks inside the window pass through")
        send(.leftMouseDown, 500, edge - 6, to: view)
        for x in stride(from: 504.0, through: 640, by: 4) { send(.leftMouseDragged, x, edge - 6, to: view) }
        XCTAssertGreaterThan(try XCTUnwrap(world.balls.first).radius, 7, "Rolling makes the ball bigger")
        for step in 1...8 { send(.leftMouseDragged, 640 + Double(step) * 14, edge - 6 - Double(step) * 18, to: view) }
        send(.leftMouseUp, 752, edge - 150, to: view)
        XCTAssertNil(world.draggingID)
        for _ in 0..<600 { world.update(delta: 1.0 / 60) }
        XCTAssertTrue(world.drainEvents().contains { if case .snowballSplat = $0 { true } else { false } })
    }

    func testFingerLeavesAGroove() {
        let (world, view, _) = stage(.finger)
        let before = depth(world, 450)
        send(.leftMouseDown, 400, edge - 8, to: view)
        for x in stride(from: 402.0, through: 500, by: 3) { send(.leftMouseDragged, x, edge - 6, to: view) }
        send(.leftMouseUp, 500, edge - 6, to: view)
        XCTAssertFalse(world.carving)
        XCTAssertLessThan(depth(world, 450), before - 2)
    }

    func testSnowmanIsPickedUpAndPutDownWithAnyTool() throws {
        let (world, view, _) = stage(.mitten)
        world.spawnSnowman(at: Point(600, edge - 18))
        for _ in 0..<30 { world.update(delta: 1.0 / 60) }
        let body = try XCTUnwrap(world.snowmen.first).rig().base
        XCTAssertFalse(world.hitTest(body, tool: .mitten), "Without ⌥ the snowman does not catch clicks")
        XCTAssertTrue(world.hitTest(body, tool: .mitten, alternate: true))
        send(.leftMouseDown, body.x, body.y, to: view)
        XCTAssertTrue(world.holdingSnowman)
        for step in 1...10 { send(.leftMouseDragged, body.x + Double(step) * 5, body.y - Double(step) * 8, to: view) }
        send(.leftMouseUp, body.x + 50, body.y - 80, to: view)
        XCTAssertFalse(world.holdingSnowman)
        for _ in 0..<900 { world.update(delta: 1.0 / 60) }
        XCTAssertEqual(world.snowmen.count, 1)
    }

    func testHidingTheOverlayDropsWhateverIsHeld() {
        let (world, view, _) = stage(.snowball)
        send(.leftMouseDown, 500, edge - 6, to: view)
        XCTAssertNotNil(world.draggingID)
        view.cancelInteraction()
        XCTAssertNil(world.draggingID)
    }

    // MARK: Photo, GIF, sound, globe

    private func picture(_ width: Int, _ height: Int, shade: CGFloat) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: shade, green: 0.3, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    func testGIFIsWrittenAndLoops() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zaokonye-\(UUID().uuidString).gif")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try XCTUnwrap(GIFWriter(url: url, expectedFrames: 5))
        for i in 0..<5 {
            let frame = try XCTUnwrap(CaptureMedia.compose(picture(1600, 1000, shade: CGFloat(i) / 5), maxWidth: 800))
            XCTAssertEqual([frame.width, frame.height], [800, 500])
            writer.add(frame, delay: 1.0 / 15)
        }
        XCTAssertTrue(writer.finish())
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 5)
    }

    func testGIFSurvivesMoreFramesThanPlanned() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zaokonye-\(UUID().uuidString).gif")
        defer { if FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.removeItem(at: url) } }
        let writer = try XCTUnwrap(GIFWriter(url: url, expectedFrames: 5))
        for i in 0..<30 { writer.add(picture(40, 30, shade: CGFloat(i) / 30), delay: 0.07) }
        XCTAssertTrue(writer.finish())
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 10)
    }

    /// Records a small window of the test itself. Needs Screen Recording access: ZAOKONYE_CAPTURE=1 swift test
    func testRecorderWritesALiveGIF() async throws {
        guard ProcessInfo.processInfo.environment["ZAOKONYE_CAPTURE"] != nil else { throw XCTSkip("Needs Screen Recording access") }
        _ = NSApplication.shared
        let window = NSPanel(contentRect: NSRect(x: 200, y: 200, width: 320, height: 200), styleMask: [.titled, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.backgroundColor = .systemBlue
        window.orderFrontRegardless()
        defer { window.close() }
        let blink = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { window.backgroundColor = window.backgroundColor == .systemBlue ? .systemGreen : .systemBlue }
        }
        defer { blink.invalidate() }
        try await Task.sleep(nanoseconds: 500_000_000)
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let shared = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
        let configuration = SCStreamConfiguration()
        configuration.width = 320; configuration.height = 200
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 12)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zaokonye-\(UUID().uuidString).gif")
        defer { if FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.removeItem(at: url) } }
        let recorder = GIFRecorder(writer: try XCTUnwrap(GIFWriter(url: url, expectedFrames: 24)), seconds: 2)
        let frames = try await recorder.record(filter: SCContentFilter(desktopIndependentWindow: shared), configuration: configuration)
        XCTAssertGreaterThan(frames, 8)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), frames)
    }

    func testCaptureKeepsTheSnowOverlayInTheFrame() throws {
        guard let screen = NSScreen.screens.first, MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Needs a screen and Metal") }
        let context = try MetalContext(shader: shader)
        let store = SettingsStore()
        let wasEnabled = store.enabled
        defer { store.enabled = wasEnabled }
        store.enabled = false   // nothing appears on the screen
        let overlay = DesktopOverlay(screen: screen, context: context, settings: store, snapshot: WindowTracker.snapshot())
        defer { overlay.close() }
        XCTAssertEqual(overlay.view.window?.title, overlayWindowTitle)
        XCTAssertEqual(overlay.view.window?.ignoresMouseEvents, true)
        XCTAssertEqual(overlay.view.window?.isVisible, false)
        XCTAssertTrue(overlay.view.isPaused)
    }

    private var shader: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/Zaokonye/Resources/Snow.metal").standardizedFileURL
    }

    func testEverySoundIsAudibleAndDoesNotClip() {
        var random = SeededRandom(seed: 7)
        for sound in SoundEngine.Sound.allCases {
            let samples = SoundSynth.render(sound, variant: 0, random: &random)
            let peak = samples.map(abs).max() ?? 0
            XCTAssertGreaterThan(peak, 0.05, "\(sound)")
            XCTAssertLessThanOrEqual(peak, 1, "\(sound)")
        }
    }

    func testGlobeSnowRisesWhenShakenAndSettles() {
        let globe = SnowGlobeSim(radius: 80)
        for _ in 0..<1800 { globe.advance(1.0 / 60) }
        let still = globe.flakes.filter { !$0.settled }.count
        globe.shake(velocityChange: CGVector(dx: 900, dy: -500))
        for _ in 0..<20 { globe.advance(1.0 / 60) }
        XCTAssertGreaterThan(globe.flakes.filter { !$0.settled }.count, still)
    }

    // MARK: Settings panel

    /// Lays the panel out in both languages. ZAOKONYE_SHOTS=<folder> also saves the pictures.
    func testSettingsPanelFitsInBothLanguages() throws {
        defer { L10n.isRussian = L10n.resolve(.auto) }
        for russian in [true, false] {
            for more in [false, true] {
                let store = SettingsStore()
                store.preferences = Preferences()
                L10n.isRussian = russian
                let folder = ProcessInfo.processInfo.environment["ZAOKONYE_SHOTS"].map { URL(fileURLWithPath: $0) }
                let url = (folder ?? FileManager.default.temporaryDirectory).appendingPathComponent("panel-\(russian ? "ru" : "en")-\(more ? "more" : "main").png")
                try SettingsSnapshot.render(store: store, to: url, showMore: more)
                let image = try XCTUnwrap(NSImage(contentsOf: url))
                XCTAssertGreaterThan(image.size.height, 300)
                if folder == nil { try FileManager.default.removeItem(at: url) }
            }
        }
    }
}
