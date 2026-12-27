import AppKit
import Darwin
import NetoraCore

/// Reads per-process cumulative socket byte counters using Apple's built-in `/usr/bin/nettop`.
///
/// Why nettop: it is Apple-supplied, needs no root, no kernel extension and no Network Extension,
/// and reports per-process byte totals from the kernel's network statistics (`ntstat`).
/// Limitations (documented in the README):
/// * Bytes of a process that exits between two samples are not readable → shown as "Unattributed".
/// * Counts are per socket and cover Wi‑Fi/wired interfaces only (`-t wifi -t wired`): loopback and
///   AWDL traffic is excluded, matching the interface totals.
/// * Values are attribution of measured traffic, not an independent measurement; interface totals remain authoritative.
enum NettopSampler {
    static let path = "/usr/bin/nettop"

    static var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: path) }

    /// One-shot snapshot (`-L 1`). Takes ~20 ms. Returns nil if nettop failed.
    static func sample(timeout: TimeInterval = 5) -> [ProcessCounter]? {
        guard isAvailable else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["-P", "-L", "1", "-x", "-n", "-J", "bytes_in,bytes_out", "-t", "wifi", "-t", "wired"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = DispatchTime.now() + timeout
        let group = DispatchGroup()
        group.enter()
        var data = Data()
        DispatchQueue.global(qos: .utility).async {
            data = out.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        if group.wait(timeout: deadline) == .timedOut {
            process.terminate()
            return nil
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return NettopParser.parse(String(decoding: data, as: UTF8.self))
    }
}

/// Resolves PIDs to executable paths, start times and parent applications (cached by PID + start time).
final class ProcessResolver {
    private var cache: [ProcessKey: AppIdentity] = [:]

    func startTime(of pid: Int32) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec
    }

    func executablePath(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard n > 0 else { return nil }
        return String(cString: buffer)
    }

    func identity(pid: Int32, name: String) -> AppIdentity {
        let key = ProcessKey(pid: pid, startTime: startTime(of: pid) ?? 0)
        if let hit = cache[key] { return hit }
        let id = AppIdentity.resolve(executablePath: executablePath(of: pid), processName: name)
        if cache.count > 4_000 { cache.removeAll() }
        cache[key] = id
        return id
    }
}

/// App icons, cached (main-thread use).
@MainActor
enum AppIconCache {
    private static var cache: [String: NSImage] = [:]
    private static let maxEntries = 150

    /// Drops every cached icon. Called when the dashboard closes; icons are rebuilt on demand.
    static func removeAll() { cache.removeAll() }

    static func icon(for app: AppIdentity) -> NSImage {
        if let hit = cache[app.id] { return hit }
        let image: NSImage
        if let path = app.bundlePath, FileManager.default.fileExists(atPath: path), hasOwnIcon(bundlePath: path) {
            image = thumbnail(NSWorkspace.shared.icon(forFile: path))
        } else if app.id == AppIdentity.unattributed.id {
            image = tile(symbol: "questionmark", top: 0x9CA3AF, bottom: 0x6B7280)
        } else if app.isSystem {
            // macOS background services have no icon of their own (macOS would show a generic "exec" file icon).
            image = tile(symbol: "gearshape.fill", top: 0x8E9AAF, bottom: 0x4B5563)
        } else {
            // Command-line tools and other plain executables.
            image = tile(symbol: "terminal.fill", top: 0x3F3F46, bottom: 0x18181B)
        }
        image.size = NSSize(width: 32, height: 32)
        if cache.count >= maxEntries { cache.removeAll() }
        cache[app.id] = image
        return image
    }

    /// Some bundles (command-line tools packaged as .app, helpers) declare no icon, and macOS would draw a blank one.
    private static func hasOwnIcon(bundlePath: String) -> Bool {
        guard let info = Bundle(path: bundlePath)?.infoDictionary else { return true }
        return info["CFBundleIconFile"] != nil || info["CFBundleIconName"] != nil || info["CFBundleIcons"] != nil
    }

    /// A small app-style icon: rounded square with a gradient and a white SF Symbol, 64 × 64 px for Retina.
    private static func tile(symbol: String, top: UInt32, bottom: UInt32) -> NSImage {
        func color(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        let points = NSSize(width: 32, height: 32)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return NSImage() }
        rep.size = points
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        // Same proportions as a macOS app icon: ~80 % of the canvas, corner radius ~22 % of the tile.
        let rect = NSRect(x: 3, y: 3, width: 26, height: 26)
        NSGradient(colors: [color(top), color(bottom)])?.draw(in: NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6), angle: -90)
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            let s = glyph.size
            glyph.draw(in: NSRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height))
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: points)
        image.addRepresentation(rep)
        return image
    }

    /// Workspace icons carry every resolution up to 1024 px (several MB each once decoded). The UI shows them at
    /// 32 pt at most, so keep a single 64 × 64 px bitmap (enough for Retina) instead.
    private static func thumbnail(_ source: NSImage) -> NSImage {
        let points = NSSize(width: 32, height: 32)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return source }
        rep.size = points
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        source.draw(in: NSRect(origin: .zero, size: points))
        NSGraphicsContext.restoreGraphicsState()
        let small = NSImage(size: points)
        small.addRepresentation(rep)
        return small
    }
}
