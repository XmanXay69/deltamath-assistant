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

    /// The lines of text on the picture, top to bottom.
    static func lines(in image: CGImage) async -> [String] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false   // "3x+5" must stay "3x+5", not become a word
        guard let observations = try? await request.perform(on: image) else { return [] }
        // Vision measures from the bottom-left; sort top to bottom, then left to right.
        let sorted = observations.sorted {
            let a = $0.boundingBox, b = $1.boundingBox
            if abs(a.origin.y - b.origin.y) > 0.01 { return a.origin.y > b.origin.y }
            return a.origin.x < b.origin.x
        }
        return sorted.compactMap { $0.topCandidates(1).first?.string }
    }
}
