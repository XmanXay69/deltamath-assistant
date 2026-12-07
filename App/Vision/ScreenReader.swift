//
//  ScreenReader.swift
//  Reading the words on a screenshot with Apple's on-device text
//  recognition (the Vision framework). It's free, fast and private: nothing
//  leaves your Mac. It isn't good enough to read math notation reliably
//  (Claude does that), but it's perfect for noticing that the question on
//  screen changed (see QuestionTracker.swift) and for spotting "Correct!".
//

import CoreGraphics
import Vision

enum ScreenReader {

    /// The lines of text on the picture, top to bottom, without the browser's
    /// tabs, address bar and bookmarks (QuestionTracker.withoutBrowserBars).
    static func lines(in image: CGImage) async -> [String] {
        lines(from: QuestionTracker.withoutBrowserBars(await texts(in: image)))
    }

    /// The text in one part of a picture, read again zoomed in (`zoom`×) so short
    /// words like "Yes" on a small button get read. Places are fractions of the
    /// whole picture, like `texts(in:)`.
    static func texts(in image: CGImage, region: CGRect, zoom: CGFloat = 3) async -> [ScreenText] {
        let region = region.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixels = CGRect(x: region.minX * CGFloat(image.width), y: region.minY * CGFloat(image.height),
                            width: region.width * CGFloat(image.width), height: region.height * CGFloat(image.height)).integral
        guard !region.isEmpty, let crop = image.cropping(to: pixels) else { return [] }
        let width = Int(CGFloat(crop.width) * zoom), height = Int(CGFloat(crop.height) * zoom)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        context.interpolationQuality = .high
        context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let zoomed = context.makeImage() else { return [] }
        func back(_ box: CGRect) -> CGRect {
            CGRect(x: region.minX + box.minX * region.width, y: region.minY + box.minY * region.height,
                   width: box.width * region.width, height: box.height * region.height)
        }
        return await texts(in: zoomed).map { text in
            var text = text
            text.box = back(text.box)
            text.words = text.words.map { var word = $0; word.box = back(word.box); return word }
            return text
        }
    }

    /// The text of `texts` as lines, top to bottom, then left to right (like `lines(in:)`).
    static func lines(from texts: [ScreenText]) -> [String] {
        texts.sorted {
            if abs($0.box.minY - $1.box.minY) > 0.01 { return $0.box.minY < $1.box.minY }
            return $0.box.minX < $1.box.minX
        }.map(\.text)
    }

    /// The lines of text and where each one is, as fractions of the picture
    /// from its top-left corner (for finding the Submit button).
    static func texts(in image: CGImage) async -> [ScreenText] {
        guard #available(macOS 15, *) else { return await olderTexts(in: image) }
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false   // "3x+5" must stay "3x+5", not become a word
        guard let observations = try? await request.perform(on: image) else { return [] }
        func topLeft(_ box: CGRect) -> CGRect {   // Vision measures from the bottom-left
            CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        }
        return observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string
            var line = ScreenText(text: text, box: topLeft(observation.boundingBox.cgRect))
            // Short lines: where each word is (two buttons can be read as one line).
            var wordRanges: [Range<String.Index>] = []
            text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { _, range, _, _ in wordRanges.append(range) }
            if (2...4).contains(wordRanges.count) {
                line.words = wordRanges.compactMap { range in
                    candidate.boundingBox(for: range).map { ScreenText(text: String(text[range]), box: topLeft($0.boundingBox.cgRect)) }
                }
            }
            return line
        }
    }

    /// The same with Vision's older request, for macOS 13 and 14 (off the main thread: it waits).
    @concurrent nonisolated static func olderTexts(in image: CGImage) async -> [ScreenText] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil,
              let observations = request.results else { return [] }
        func topLeft(_ box: CGRect) -> CGRect {   // Vision measures from the bottom-left
            CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        }
        return observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string
            var line = ScreenText(text: text, box: topLeft(observation.boundingBox))
            var wordRanges: [Range<String.Index>] = []
            text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { _, range, _, _ in wordRanges.append(range) }
            if (2...4).contains(wordRanges.count) {
                line.words = wordRanges.compactMap { range in
                    (try? candidate.boundingBox(for: range)).flatMap { $0 }
                        .map { ScreenText(text: String(text[range]), box: topLeft($0.boundingBox)) }
                }
            }
            return line
        }
    }
}
