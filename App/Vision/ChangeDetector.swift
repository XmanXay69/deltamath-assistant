//
//  ChangeDetector.swift
//  Deciding whether the window "meaningfully changed" since the last
//  screenshot, the same way Window Watcher does it (capture.py):
//  shrink each screenshot to a small grayscale copy and count how many of
//  its pixels changed. Most screenshots look the same as the last one, so
//  this keeps the app from sending anything to Claude when nothing happened.
//

import CoreGraphics

/// A small grayscale copy of a screenshot, for comparing.
nonisolated struct Thumbnail: Equatable, Sendable {
    let width: Int
    let height: Int
    let pixels: [UInt8]   // one brightness value (0-255) per pixel, row by row
}

nonisolated struct ChangeSettings: Equatable, Sendable {
    /// Width of the small copy, in pixels (Window Watcher: THUMB_WIDTH = 160).
    var thumbnailWidth = 160
    /// Brightness difference (0-255) that counts as a changed pixel (PIXEL_TOLERANCE = 18).
    var pixelTolerance = 18
    /// Changed when at least this share of the small copy changed (CHANGE_THRESHOLD = 0.002).
    /// Raise it if a blinking cursor or a clock causes too many updates.
    var threshold = 0.002
}

nonisolated enum ChangeDetector {

    static func thumbnail(of image: CGImage, width: Int = 160) -> Thumbnail? {
        guard image.width > 0, image.height > 0 else { return nil }
        let height = max(1, Int((Double(image.height) * Double(width) / Double(image.width)).rounded()))
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? Thumbnail(width: width, height: height, pixels: pixels) : nil
    }

    /// How many pixels differ by more than the tolerance.
    static func changedPixels(_ old: Thumbnail, _ new: Thumbnail, tolerance: Int) -> Int {
        var count = 0
        for index in 0..<min(old.pixels.count, new.pixels.count)
        where abs(Int(old.pixels[index]) - Int(new.pixels[index])) > tolerance {
            count += 1
        }
        return count
    }

    /// True if the two small copies differ by more than the threshold
    /// (or if there's nothing to compare with, or the window was resized).
    static func changed(_ old: Thumbnail?, _ new: Thumbnail, settings: ChangeSettings = ChangeSettings()) -> Bool {
        guard let old else { return true }
        guard old.width == new.width, old.height == new.height else { return true }
        let changed = changedPixels(old, new, tolerance: settings.pixelTolerance)
        return Double(changed) >= settings.threshold * Double(new.width * new.height)
    }
}
