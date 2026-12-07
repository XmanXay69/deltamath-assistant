//
//  WindowCapture.swift
//  Finding windows and taking screenshots of them with ScreenCaptureKit,
//  ported from Window Watcher's capture.py (same rules, same sizes).
//
//  ScreenCaptureKit can capture one window by itself, even when other
//  windows cover it. It can't capture a minimized window or one on another
//  Space (desktop), because macOS doesn't draw those.
//
//  Each capture keeps the full-resolution picture. From it the app makes:
//    - an overview no bigger than Claude's preferred size (Window Watcher's
//      MAX_LONG_EDGE = 1568 and MAX_PIXELS = 1,150,000), used for the preview,
//      change detection and as Claude's first image;
//    - with "extra detail" on, four overlapping closer views (one per corner),
//      so small exponents and minus signs stay sharp. Claude would otherwise
//      see a big window shrunk to half its size.
//

import AppKit
@preconcurrency import ScreenCaptureKit

/// One window that can be captured.
nonisolated struct CaptureWindow: Identifiable, Equatable, Hashable, Sendable {
    let windowID: CGWindowID
    let pid: pid_t
    let appName: String
    let bundleID: String?
    let title: String
    /// Where it is on screen, measured from the top-left of the main screen (points).
    let frame: CGRect

    var id: CGWindowID { windowID }

    /// "Google Chrome — DeltaMath", without Chrome's "- Google Chrome - <profile>" ending.
    @MainActor var label: String {
        let shortTitle = TitleMatcher.withoutBrowserName(title)
        return shortTitle.isEmpty ? "\(appName) — (no title)" : "\(appName) — \(shortTitle)"
    }

    var looksLikeDeltaMath: Bool { title.localizedCaseInsensitiveContains("deltamath") }
    func looks(like site: Site) -> Bool { site.matches(title: title) }
}

nonisolated enum CaptureError: Error, Equatable, Sendable {
    case noPermission, windowClosed, notOnScreen, failed(String)

    var message: String {
        switch self {
        case .noPermission: return "Screen Recording permission is turned off."
        case .windowClosed: return "The window you were watching was closed. Choose another window."
        case .notOnScreen: return "The window is minimized or on another desktop, so macOS can't capture it right now."
        case .failed(let text): return "macOS couldn't capture the window: \(text)"
        }
    }
}

nonisolated struct CaptureSizes: Equatable, Sendable {
    var maxLongEdge = 1568
    var maxPixels = 1_150_000
    var extraDetail = true
}

/// One screenshot, plus the smaller versions made from it.
nonisolated struct Frame: @unchecked Sendable {
    let full: CGImage
    let overview: CGImage
    let window: CaptureWindow
    let time: Date
    let thumbnail: Thumbnail?

    /// The closer views for Claude (empty when the window is small enough to need none).
    func detailTiles(sizes: CaptureSizes) -> [CGImage] {
        guard sizes.extraDetail, full.width > overview.width * 5 / 4 else { return [] }
        return ImageTools.tiles(of: full, sizes: sizes)
    }
}

enum WindowCapture {

    /// The normal app windows on screen right now, DeltaMath windows first, then by app name.
    /// Menu bars, the Dock, tiny helper windows and this app's own windows are left out.
    static func listWindows(site: Site = .deltaMath) async throws -> [CaptureWindow] {
        let windows = try await shareableWindows(onScreenOnly: true)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let list = windows.compactMap { window -> CaptureWindow? in
            guard let app = window.owningApplication, app.processID != ownPID,
                  window.windowLayer == 0,                                  // normal windows only
                  window.frame.width >= 120, window.frame.height >= 80 else { return nil }
            return info(window)
        }
        return list.sorted {
            if $0.looks(like: site) != $1.looks(like: site) { return $0.looks(like: site) }
            return ($0.appName.lowercased(), $0.title.lowercased()) < ($1.appName.lowercased(), $1.title.lowercased())
        }
    }

    /// Takes a screenshot of one window. Returns fresh window info too (the title may have changed).
    static func capture(_ windowID: CGWindowID, sizes: CaptureSizes) async throws -> Frame {
        // Look the window up again each time so we notice if it was closed.
        let all = try await shareableWindows(onScreenOnly: false)
        guard let window = all.first(where: { $0.windowID == windowID }) else { throw CaptureError.windowClosed }
        guard window.isOnScreen else { throw CaptureError.notOnScreen }

        let image: CGImage
        if #available(macOS 14, *) {
            // "Desktop independent window": just this window, even with others on top of it.
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let configuration = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)   // 2 on Retina screens
            configuration.width = max(1, Int(window.frame.width * scale))
            configuration.height = max(1, Int(window.frame.height * scale))
            configuration.showsCursor = false                 // the mouse pointer would count as a "change"
            configuration.scalesToFit = true
            do {
                image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            } catch {
                if !ScreenPermission.isGranted { throw CaptureError.noPermission }
                throw CaptureError.failed(error.localizedDescription)
            }
        } else {
            // macOS 13: the older way to picture one window (also without what's on top of it).
            guard let picture = CGWindowListCreateImage(.null, .optionIncludingWindow, windowID,
                                                        [.boundsIgnoreFraming, .bestResolution]),
                  picture.width > 1 else {
                if !ScreenPermission.isGranted { throw CaptureError.noPermission }
                throw CaptureError.failed("macOS didn't return a picture of the window")
            }
            image = picture
        }
        let overview = ImageTools.fit(image, sizes: sizes)
        return Frame(full: image, overview: overview, window: info(window), time: Date(),
                     thumbnail: ChangeDetector.thumbnail(of: overview))
    }

    private static func shareableWindows(onScreenOnly: Bool) async throws -> [SCWindow] {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: onScreenOnly)
            return content.windows
        } catch {
            if !ScreenPermission.isGranted { throw CaptureError.noPermission }
            throw CaptureError.failed(error.localizedDescription)
        }
    }

    private static func info(_ window: SCWindow) -> CaptureWindow {
        let app = window.owningApplication
        return CaptureWindow(windowID: window.windowID, pid: app?.processID ?? 0,
                             appName: app?.applicationName ?? "Unknown app", bundleID: app?.bundleIdentifier,
                             title: window.title ?? "", frame: window.frame)
    }
}

/// Resizing, cutting and saving pictures.
nonisolated enum ImageTools {

    /// The part of a screenshot the window was actually drawn in, as fractions of
    /// the picture (the rest is see-through). The whole picture if it's all drawn.
    static func drawnBounds(of image: CGImage) -> CGRect {
        let width = image.width, height = image.height
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        // In the bitmap, row 0 is the top of the picture.
        func drawn(_ x: Int, _ y: Int) -> Bool { pixels[(y * width + x) * 4 + 3] > 8 }
        var minX = width, maxX = -1, minY = height, maxY = -1
        let step = 2
        for y in stride(from: 0, to: height, by: step) {
            for x in stride(from: 0, to: width, by: step) where drawn(x, y) {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let w = Double(width), h = Double(height)
        return CGRect(x: Double(minX) / w, y: Double(minY) / h,
                      width: Double(min(maxX + step, width) - minX) / w, height: Double(min(maxY + step, height) - minY) / h)
    }


    /// The image shrunk (never enlarged) to fit the size limits.
    static func fit(_ image: CGImage, sizes: CaptureSizes) -> CGImage {
        let width = Double(image.width), height = Double(image.height)
        let shrink = min(1, Double(sizes.maxLongEdge) / max(width, height), (Double(sizes.maxPixels) / (width * height)).squareRoot())
        guard shrink < 0.999 else { return image }
        return scaled(image, width: Int(width * shrink), height: Int(height * shrink)) ?? image
    }

    static func scaled(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Four overlapping corners of the picture, each shrunk to fit the limits if needed.
    static func tiles(of image: CGImage, sizes: CaptureSizes) -> [CGImage] {
        let w = image.width, h = image.height
        let tileW = Int(Double(w) * 0.56), tileH = Int(Double(h) * 0.56)   // 12% overlap in the middle
        let origins = [(0, 0), (w - tileW, 0), (0, h - tileH), (w - tileW, h - tileH)]
        return origins.compactMap { x, y in
            image.cropping(to: CGRect(x: x, y: y, width: tileW, height: tileH)).map { fit($0, sizes: sizes) }
        }
    }

    static func pngData(_ image: CGImage) -> Data? {
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .png, properties: [:])
    }

    static func jpegData(_ image: CGImage, quality: Double = 0.8) -> Data? {
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let data = pngData(image) else { throw CaptureError.failed("couldn't save the screenshot") }
        try data.write(to: url)
    }

    /// A small copy for the history list.
    static func historyThumbnail(_ image: CGImage) -> Data? {
        let width = 480
        let height = max(1, Int(Double(image.height) * Double(width) / Double(image.width)))
        return scaled(image, width: width, height: height).flatMap { jpegData($0, quality: 0.7) }
    }
}
