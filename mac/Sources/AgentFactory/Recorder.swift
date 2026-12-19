import AppKit

/// Demo recording, for making the README video: with AFAPP_RECORD=<folder>, the app writes its main
/// window (title bar included) as numbered PNG frames at AFAPP_RECORD_FPS (default 20) frames a
/// second. It draws only its own window, so it needs no screen recording permission.
@MainActor
enum Recorder {
    private static var timer: Timer?
    private static var n = 0
    private static var activity: NSObjectProtocol?

    static func startIfAsked() {
        guard let dir = ProcessInfo.processInfo.environment["AFAPP_RECORD"], !dir.isEmpty, timer == nil else { return }
        let fps = Double(ProcessInfo.processInfo.environment["AFAPP_RECORD_FPS"] ?? "") ?? 20
        if let size = ProcessInfo.processInfo.environment["AFAPP_WINDOW"]?.split(separator: "x").compactMap({ Double($0) }), size.count == 2,
           let win = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }) {
            win.setFrame(NSRect(x: 80, y: 80, width: size[0], height: size[1]), display: true)
        }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // keep full speed while in the background (no App Nap, no timer coalescing)
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Recording a demo")
        let t = Timer(timeInterval: 1 / fps, repeats: true) { _ in MainActor.assumeIsolated { snap(dir) } }
        t.tolerance = 0
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// CGWindowListCreateImage is unavailable in the current SDK but still works for an app's own
    /// windows; it is far faster than drawing the view hierarchy again.
    private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    private static let createImage: CreateImage? = {
        guard let h = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
              let f = dlsym(h, "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(f, to: CreateImage.self)
    }()

    private static func snap(_ dir: String) {
        guard let win = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 && $0.contentView != nil }) else { return }
        var img: CGImage?
        if let createImage {
            // kCGWindowListOptionIncludingWindow = 1 << 3, kCGWindowImageBoundsIgnoreFraming = 1 << 0
            img = createImage(.null, 1 << 3, UInt32(win.windowNumber), 1 << 0)?.takeRetainedValue()
        }
        if img == nil, let v = win.contentView?.superview, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep); img = rep.cgImage
        }
        guard let img else { return }
        n += 1
        let url = URL(fileURLWithPath: dir).appendingPathComponent(String(format: "f%05d.png", n))
        let i = img
        DispatchQueue.global(qos: .userInitiated).async {
            let rep = NSBitmapImageRep(cgImage: i)
            if let data = rep.representation(using: .png, properties: [:]) { try? data.write(to: url) }
        }
    }
}
