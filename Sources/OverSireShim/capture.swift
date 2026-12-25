import AppKit
import CoreImage
@preconcurrency import ScreenCaptureKit

// The screen capture: an overlay on each display, one screenshot, and the store of the shots that did not go out.

/// One screenshot for the home. `kind` is `window` or `area`.
struct Shot: Codable, Equatable, Sendable {
    var data = Data()
    var type = "image/png"
    var app = ""
    var title = ""
    var kind = "window"

    private enum CodingKeys: CodingKey { case type, app, title, kind }
}

/// Point and pixel math. Cocoa global points have the origin at the bottom left of the main screen.
/// Window list bounds and image pixels have it at the top left.
enum SnapGeometry {
    /// A rect in Cocoa global points as pixels of the display image.
    static func pixels(_ r: CGRect, display: CGRect, scale: CGFloat) -> CGRect {
        let r = r.intersection(display)
        return CGRect(x: ((r.minX - display.minX) * scale).rounded(), y: ((display.maxY - r.maxY) * scale).rounded(),
                      width: (r.width * scale).rounded(), height: (r.height * scale).rounded())
    }

    /// A window list rect in Cocoa global points.
    static func cocoa(_ r: CGRect, mainHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: mainHeight - r.maxY, width: r.width, height: r.height)
    }

    /// The display that holds the center of the rect, else the one with the most overlap.
    static func display(for r: CGRect, in frames: [CGRect]) -> Int? {
        let center = CGPoint(x: r.midX, y: r.midY)
        if let i = frames.firstIndex(where: { $0.contains(center) }) { return i }
        let areas = frames.map { frame -> CGFloat in
            let common = frame.intersection(r)
            return common.isNull ? 0 : common.width * common.height
        }
        guard let most = areas.max(), most > 0 else { return nil }
        return areas.firstIndex(of: most)
    }
}

/// One window on the screen. The window list goes from front to back.
struct SnapWindow: Sendable {
    var id: CGWindowID
    var app: String
    var title: String
    var frame: CGRect  // Cocoa global points

    @MainActor
    static func onScreen() -> [SnapWindow] {
        let main = NSScreen.screens.first?.frame.height ?? 0
        let me = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0, let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: bounds),
                  r.width > 40, r.height > 40 else { return nil }
            return SnapWindow(id: id, app: info[kCGWindowOwnerName as String] as? String ?? "",
                              title: info[kCGWindowName as String] as? String ?? "", frame: SnapGeometry.cocoa(r, mainHeight: main))
        }
    }
}

private enum CaptureError: Error { case gone, encode, noFrame }

/// The overlay and the capture. Click a window or drag an area; Space changes the mode; Esc cancels.
@MainActor
final class SnapCapturer {
    enum Mode { case window, area }

    /// What to take from the screen.
    private enum Target: Sendable {
        case window(SnapWindow, scale: CGFloat)
        case area(CGRect, display: CGDirectDisplayID, frame: CGRect, scale: CGFloat, under: SnapWindow?)
    }

    /// The daemon takes at most this. A larger image goes as JPEG.
    private nonisolated static let largest = 20 << 20

    /// `more` is true when Shift keeps the overlay for the next shot.
    private let onShot: (Shot, _ more: Bool) -> Void
    private var overlays: [SnapOverlay] = []
    private var windows: [SnapWindow] = []
    private var mode = Mode.window
    private var previousApp: NSRunningApplication?

    init(onShot: @escaping (Shot, _ more: Bool) -> Void) { self.onShot = onShot }

    func start() {
        guard overlays.isEmpty else { return cancel() }
        guard CGPreflightScreenCaptureAccess() else { return askPermission() }
        previousApp = NSWorkspace.shared.frontmostApplication
        windows = SnapWindow.onScreen()
        mode = .window
        overlays = NSScreen.screens.map { SnapOverlay(screen: $0, capturer: self) }
        NSApp.activate(ignoringOtherApps: true)
        overlays.forEach { $0.orderFrontRegardless() }
        let mouse = NSEvent.mouseLocation
        (overlays.first { $0.frame.contains(mouse) } ?? overlays.first)?.makeKey()
        hover(at: mouse)
    }

    private func askPermission() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Turn on Screen Recording"
        alert.informativeText = "OverSire needs the Screen Recording permission to take snaps. Turn it on for OverSire, then open OverSire again."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, !CGRequestScreenCaptureAccess(),
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        NSWorkspace.shared.open(url)
    }

    func cancel() {
        hide()
        previousApp?.activate()
        previousApp = nil
    }

    private func hide() {
        overlays.forEach { $0.orderOut(nil) }
        overlays = []
    }

    func toggleMode(at point: CGPoint) {
        mode = mode == .window ? .area : .window
        hover(at: point)
    }

    private func window(at point: CGPoint) -> SnapWindow? { windows.first { $0.frame.contains(point) } }

    func hover(at point: CGPoint) {
        let hit = mode == .window ? window(at: point)?.frame : nil
        overlays.forEach { $0.show(highlight: hit, selection: nil, mode: mode) }
    }

    func drag(_ r: CGRect) { overlays.forEach { $0.show(highlight: nil, selection: r, mode: mode) } }

    func click(at point: CGPoint, more: Bool) {
        guard mode == .window, let window = window(at: point) else { return }
        take(.window(window, scale: screen(for: window.frame)?.backingScaleFactor ?? 2), more: more)
    }

    func select(_ r: CGRect, more: Bool) {
        let center = CGPoint(x: r.midX, y: r.midY)
        guard r.width >= 8, r.height >= 8, let screen = screen(for: r),
              let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        else { return hover(at: center) }
        take(.area(r, display: display, frame: screen.frame, scale: screen.backingScaleFactor, under: window(at: center)), more: more)
    }

    private func screen(for r: CGRect) -> NSScreen? {
        SnapGeometry.display(for: r, in: NSScreen.screens.map(\.frame)).map { NSScreen.screens[$0] }
    }

    private func take(_ target: Target, more: Bool) {
        // The capture leaves the windows of the shim out, so the overlay can stay.
        if more { hover(at: NSEvent.mouseLocation) } else { hide() }
        Task {
            do {
                onShot(try await Self.capture(target), more)
            } catch {
                NSLog("OverSire: the capture failed: %@", error.localizedDescription)
                NSSound.beep()
            }
        }
    }

    private nonisolated static func capture(_ target: Target) async throws -> Shot {
        switch target {
        case .window(let window, let scale):
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard let shared = content.windows.first(where: { $0.windowID == window.id }) else { throw CaptureError.gone }
            let image = try await image(SCContentFilter(desktopIndependentWindow: shared),
                                        config(width: window.frame.width * scale, height: window.frame.height * scale))
            return try shot(image, kind: "window", of: window)
        case .area(let r, let id, let frame, let scale, let under):
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == id }) else { throw CaptureError.gone }
            let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
            let full = try await image(filter, config(width: frame.width * scale, height: frame.height * scale))
            guard let part = full.cropping(to: SnapGeometry.pixels(r, display: frame, scale: scale)) else { throw CaptureError.gone }
            return try shot(part, kind: "area", of: under)
        }
    }

    private nonisolated static func shot(_ image: CGImage, kind: String, of window: SnapWindow?) throws -> Shot {
        let bitmap = NSBitmapImageRep(cgImage: image)
        var shot = Shot(app: window?.app ?? "", title: window?.title ?? "", kind: kind)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CaptureError.encode }
        shot.data = png
        if png.count > largest {
            guard let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { throw CaptureError.encode }
            (shot.data, shot.type) = (jpeg, "image/jpeg")
        }
        return shot
    }

    private nonisolated static func config(width: CGFloat, height: CGFloat) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = Int(width.rounded())
        config.height = Int(height.rounded())
        config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        if #available(macOS 14.0, *) { config.captureResolution = .best }
        return config
    }

    private nonisolated static func image(_ filter: SCContentFilter, _ config: SCStreamConfiguration) async throws -> CGImage {
        if #available(macOS 14.0, *) {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
        return try await OneFrame(filter: filter, config: config).take()
    }
}

/// macOS 13 has no SCScreenshotManager. A stream gives one frame, then stops.
private final class OneFrame: NSObject, SCStreamOutput, @unchecked Sendable {
    private let stream: SCStream
    private let lock = NSLock()
    private var done: CheckedContinuation<CGImage, Error>?

    init(filter: SCContentFilter, config: SCStreamConfiguration) {
        stream = SCStream(filter: filter, configuration: config, delegate: nil)
    }

    func take() async throws -> CGImage {
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
        return try await withCheckedThrowingContinuation { continuation in
            lock.withLock { done = continuation }
            stream.startCapture { [weak self] error in if let error { self?.finish(.failure(error)) } }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let pixels = buffer.imageBuffer else { return }
        let picture = CIImage(cvPixelBuffer: pixels)
        guard let image = CIContext().createCGImage(picture, from: picture.extent) else { return finish(.failure(CaptureError.noFrame)) }
        finish(.success(image))
    }

    private func finish(_ result: Result<CGImage, Error>) {
        let continuation = lock.withLock {
            defer { done = nil }
            return done
        }
        guard let continuation else { return }
        stream.stopCapture { _ in }
        continuation.resume(with: result)
    }
}

// MARK: - Overlay

/// A dim panel over one screen. It shows the window below the pointer or the rectangle of the drag.
private final class SnapOverlay: NSPanel {
    weak var capturer: SnapCapturer?
    private let view: SnapOverlayView

    init(screen: NSScreen, capturer: SnapCapturer) {
        self.capturer = capturer
        view = SnapOverlayView(frame: NSRect(origin: .zero, size: screen.frame.size))
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isReleasedWhenClosed = false
        contentView = view
        setAccessibilityLabel("Snap overlay. Click a window or drag an area. Escape cancels. Space switches mode.")
    }

    override var canBecomeKey: Bool { true }

    func show(highlight: CGRect?, selection: CGRect?, mode: SnapCapturer.Mode) {
        let origin = frame.origin
        func local(_ r: CGRect?) -> CGRect? { r.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) } }
        view.highlight = local(highlight)
        view.selection = local(selection)
        view.selectionPixels = selection.map { CGSize(width: $0.width * backingScaleFactor, height: $0.height * backingScaleFactor) }
        view.mode = mode
        view.needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: capturer?.cancel()
        case 49: capturer?.toggleMode(at: NSEvent.mouseLocation)
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { capturer?.cancel() }
}

private final class SnapOverlayView: NSView {
    var highlight: CGRect?
    var selection: CGRect?
    var selectionPixels: CGSize?
    var mode = SnapCapturer.Mode.window
    private var start: CGPoint?

    private var capturer: SnapCapturer? { (window as? SnapOverlay)?.capturer }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        super.updateTrackingAreas()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseMoved(with event: NSEvent) { capturer?.hover(at: NSEvent.mouseLocation) }
    override func mouseDown(with event: NSEvent) { start = NSEvent.mouseLocation }

    override func mouseDragged(with event: NSEvent) {
        if let start { capturer?.drag(Self.rect(start, NSEvent.mouseLocation)) }
    }

    override func mouseUp(with event: NSEvent) {
        guard let from = start else { return }
        start = nil
        let point = NSEvent.mouseLocation
        let more = event.modifierFlags.contains(.shift)
        if abs(point.x - from.x) < 4 && abs(point.y - from.y) < 4 {
            capturer?.click(at: point, more: more)
        } else {
            capturer?.select(Self.rect(from, point), more: more)
        }
    }

    private static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    override func draw(_ dirty: NSRect) {
        let hole = selection ?? highlight
        let mask = NSBezierPath(rect: bounds)
        if let hole { mask.append(NSBezierPath(rect: hole)) }
        mask.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.35).setFill()
        mask.fill()
        if let hole {
            let edge = NSBezierPath(rect: hole.insetBy(dx: -1, dy: -1))
            edge.lineWidth = 2
            NSColor(srgbRed: 0x56 / 255.0, green: 0xB4 / 255.0, blue: 0xE9 / 255.0, alpha: 1).setStroke()  // Okabe-Ito sky blue
            edge.stroke()
        }
        if let selection, let size = selectionPixels {
            label("\(Int(size.width.rounded())) × \(Int(size.height.rounded())) px", at: CGPoint(x: selection.minX, y: selection.minY - 24))
        }
        let hint = mode == .window ? "Click a window or drag an area · Space: area only · Shift: take more · ⎋ cancel"
                                   : "Drag an area · Space: windows · Shift: take more · ⎋ cancel"
        label(hint, at: CGPoint(x: bounds.midX, y: bounds.maxY - 64), centered: true)
    }

    private func label(_ text: String, at point: CGPoint, centered: Bool = false) {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attributes)
        var box = CGRect(x: centered ? point.x - size.width / 2 - 8 : point.x, y: max(4, point.y), width: size.width + 16, height: size.height + 6)
        box.origin.x = min(max(4, box.minX), bounds.maxX - box.width - 4)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        (text as NSString).draw(at: CGPoint(x: box.minX + 8, y: box.minY + 3), withAttributes: attributes)
    }
}

// MARK: - Unsent shots

/// Sends the shots. A shot that cannot go out stays on the disk until its home has it.
actor Outbox {
    enum Problem: Equatable, Sendable {
        case kept, full
        /// The home refused the file. No retry comes.
        case rejected(file: String, text: String)
    }

    private struct Meta: Codable {
        var shot: Shot
        /// Only the home of this group gets the shot.
        var group: String
        var rejected = false
    }

    nonisolated let dir: URL
    private let most: (shots: Int, bytes: Int)
    private let group: @Sendable () async -> String
    private let upload: @Sendable (Shot) async throws -> String
    private let report: @Sendable (Problem) async -> Void
    private var flushing = false

    init(dir: URL, most: (shots: Int, bytes: Int) = (20, 200 << 20), group: @escaping @Sendable () async -> String,
         upload: @escaping @Sendable (Shot) async throws -> String, report: @escaping @Sendable (Problem) async -> Void) {
        self.dir = dir
        self.most = most
        self.group = group
        self.upload = upload
        self.report = report
    }

    /// The id of the basket, or nil when the shot stays here.
    func send(_ shot: Shot) async -> String? {
        do {
            return try await upload(shot)
        } catch {
            let file = keep(Meta(shot: shot, group: await group()), shot.data)
            guard let file else {
                await report(.full)
                return nil
            }
            if Self.final(error) { await reject(file, error) } else { await report(.kept) }
            return nil
        }
    }

    /// Sends the kept shots of this group, the oldest first.
    func flush() async {
        guard !flushing else { return }
        flushing = true
        defer { flushing = false }
        let current = await group()
        for (file, meta) in kept() where !meta.rejected && meta.group == current {
            var shot = meta.shot
            guard let data = try? Data(contentsOf: file) else { continue }
            shot.data = data
            do {
                _ = try await upload(shot)
                delete(file.path)
            } catch {
                guard Self.final(error) else { return }
                await reject(file, error)
            }
        }
    }

    /// Removes a kept shot. Only a file of the folder goes away.
    func delete(_ path: String) {
        let file = URL(fileURLWithPath: path).standardizedFileURL
        guard file.deletingLastPathComponent().path == dir.standardizedFileURL.path else { return }
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: file.appendingPathExtension("json"))
    }

    /// A 4xx answer stays the same at each retry. A lost credential and a moved home do not.
    private static func final(_ error: Error) -> Bool {
        guard let status = (error as? HomeError)?.status else { return false }
        return (400..<500).contains(status) && status != 401 && status != 409
    }

    private func reject(_ file: URL, _ error: Error) async {
        let meta = file.appendingPathExtension("json")
        if var kept = (try? Data(contentsOf: meta)).flatMap({ try? JSONDecoder().decode(Meta.self, from: $0) }) {
            kept.rejected = true
            write(meta, (try? JSONEncoder().encode(kept)) ?? Data())
        }
        await report(.rejected(file: file.path, text: error.localizedDescription))
    }

    /// The image files with their data, the oldest first.
    private func kept() -> [(URL, Meta)] {
        let keys: [URLResourceKey] = [.creationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []
        func made(_ url: URL) -> Date { (try? url.resourceValues(forKeys: Set(keys)))?.creationDate ?? .distantPast }
        return files.filter { $0.pathExtension == "json" }.sorted { made($0) < made($1) }.compactMap { meta in
            guard let data = try? Data(contentsOf: meta), let kept = try? JSONDecoder().decode(Meta.self, from: data) else { return nil }
            return (meta.deletingPathExtension(), kept)
        }
    }

    /// Nil when the folder is full.
    private func keep(_ meta: Meta, _ image: Data) -> URL? {
        let files = kept().map(\.0)
        let bytes = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        guard files.count < most.shots, bytes + image.count <= most.bytes else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        let file = dir.appendingPathComponent(UUID().uuidString + (meta.shot.type == "image/png" ? ".png" : ".jpg"))
        guard write(file, image), write(file.appendingPathExtension("json"), (try? JSONEncoder().encode(meta)) ?? Data()) else { return nil }
        return file
    }

    @discardableResult
    private func write(_ file: URL, _ data: Data) -> Bool {
        FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600])
    }
}
