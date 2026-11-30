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
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false   // "3x+5" must stay "3x+5", not become a word
        guard let observations = try? await request.perform(on: image) else { return [] }
        return observations.compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            let box = observation.boundingBox.cgRect   // from the bottom-left
            return ScreenText(text: text, box: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
        }
    }
}
