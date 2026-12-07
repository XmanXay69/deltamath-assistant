//
//  Sheet.swift
//  The Physical tab: photos of a paper worksheet in, every question's answer,
//  the work behind it, and what to write on the paper out.
//
//  Each photo is turned upright (iPhone photos are often stored sideways) and
//  sent whole, plus close-ups of its top and bottom halves when it's big, so
//  small print stays readable. One Claude call solves the whole sheet.
//

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What Claude made of a whole worksheet.
nonisolated struct SheetResult: Codable, Equatable, Sendable {
    var readable: Bool
    var unreadableReason: String
    var subject: String
    var questions: [Question]

    nonisolated struct Question: Codable, Equatable, Sendable {
        var number: String
        var question: String
        var answer: String
        var answerLatex: String
        var steps: [Analysis.Step]
        var onPaper: [String]
        var tip: String
        var confidence: Analysis.SelfConfidence
        var unclear: String
        /// Set by a double-check: whether the answer held up, and how it was checked.
        var check: Check? = nil
    }

    nonisolated struct Check: Codable, Equatable, Sendable {
        var verdict: Verdict
        var note: String

        nonisolated enum Verdict: String, Codable, Sendable {
            case confirmed, corrected
        }
    }

    static func decode(_ data: Data) throws -> SheetResult {
        try SheetEngine.decoder.decode(SheetResult.self, from: data)
    }

    /// "1. x = −1, 7/4" per line, for pasting somewhere.
    var answerList: String {
        questions.map { "\($0.number). \($0.answer)" }.joined(separator: "\n")
    }
}

nonisolated enum SheetEngine {

    static let system = """
    You are an expert tutor. A student sends photos of a paper worksheet (math, physics, \
    chemistry or any other subject). You solve every question on it, show the work, and show \
    exactly what to write on the paper so the work earns full credit.
    - Read each question exactly as printed: every number, sign, exponent, unit and instruction. \
    Never invent a question that isn't on the page.
    - Solve carefully and verify every answer before you give it: substitute solutions back, \
    drop extraneous ones, check units, significant figures and rounding, re-add totals.
    - Use the method and the form the sheet asks for (by factoring, quadratic formula, show your \
    work, simplest radical form, round to the nearest tenth, scientific notation, complete sentences).
    - Answer only with the JSON the schema asks for.
    """

    static func prompt(pictures: [String], note: String) -> String {
        var text = "Solve every question on this worksheet.\n\n"
        text += pictures.joined(separator: "\n") + "\n\n"
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty { text += "The student's note (follow it): \(note)\n\n" }
        text += "List every question in order. " + fields
        return text
    }

    /// What each field of a question means (shared by solving and double-checking).
    static let fields = """
        Each lettered part (3a, 3b) is its own entry. Solve questions \
        that already have writing on them too.
        - number: as printed ("4", "7b"). With no numbers, 1, 2, 3 in reading order.
        - question: what it asks, shortly, in plain text with Unicode math (x², √, π, ≤, ½ or a/b).
        - answer: the final answer as the student should give it, in plain text with Unicode math, \
        with units. Multiple choice: the letter and the choice, like "B) 12 m/s". All solutions of \
        an equation: "x = −1 or x = 7/4".
        - answer_latex: the same final answer in LaTeX (\\frac{7}{4}, x^{2}, \\sqrt{3}) when it's \
        math, otherwise "".
        - steps: the work, one step per idea: a short title, the math in Unicode (one line per line \
        of work, separated by \\n), and a one-line explanation of why.
        - on_paper: exactly what the student writes on the paper for this question, one line per \
        entry, the way a teacher wants work shown: first what's given (the equation as printed, or \
        "Given:" with the values and units, then the formula used), then one step per line with \
        units carried through, and last the final answer starting with "Answer: ". Nothing chatty, \
        no explanations: only what goes on the paper. For a graph, diagram or table, say what to \
        draw and label, starting with "Draw: ". For a written answer, the full sentences to write.
        - tip: one short tip for writing it out (like "Box both answers" or "Show the check"), or "".
        - confidence: high when you read the question clearly and checked the answer; medium when \
        something was hard to read or could be read two ways; low when you doubt the answer.
        - unclear: what was hard to read or what you assumed, or "".
        - subject: the subject and topic, like "Algebra 2 · Logarithmic equations".
        If part of the sheet is cut off or too blurry, answer everything you can and say what's \
        missing in the affected questions' unclear. readable is false only when no question can be \
        read at all (then say why in unreadable_reason).
        """

    static let schema = sheetSchema(checked: false)

    /// One question as JSON schema; `checked` adds the double-check's verdict.
    static func questionSchema(checked: Bool) -> String {
        let required = checked ? #","check""# : ""
        let check = checked ? """
        ,"check":{"type":"object","additionalProperties":false,"required":["verdict","note"],
          "properties":{"verdict":{"type":"string","enum":["confirmed","corrected"]},"note":{"type":"string"}}}
        """ : ""
        return """
        {"type":"object","additionalProperties":false,
         "required":["number","question","answer","answer_latex","steps","on_paper","tip","confidence","unclear"\(required)],
         "properties":{
          "number":{"type":"string"},
          "question":{"type":"string"},
          "answer":{"type":"string"},
          "answer_latex":{"type":"string"},
          "steps":{"type":"array","items":{"type":"object","additionalProperties":false,
            "required":["title","math","explanation"],
            "properties":{"title":{"type":"string"},"math":{"type":"string"},"explanation":{"type":"string"}}}},
          "on_paper":{"type":"array","items":{"type":"string"}},
          "tip":{"type":"string"},
          "confidence":{"type":"string","enum":["high","medium","low"]},
          "unclear":{"type":"string"}\(check)}}
        """
    }

    static func sheetSchema(checked: Bool) -> String {
        """
        {"type":"object","additionalProperties":false,
         "required":["readable","unreadable_reason","subject","questions"],
         "properties":{
          "readable":{"type":"boolean"},
          "unreadable_reason":{"type":"string"},
          "subject":{"type":"string"},
          "questions":{"type":"array","items":\(questionSchema(checked: checked))}}}
        """
    }

    /// Solves the sheet in `photos` (one per page, already upright).
    @concurrent static func solve(photos: [CGImage], note: String, options: ClaudeCLI.Options) async throws -> SheetResult {
        let (pictures, described) = views(of: photos)
        let data = try await run(prompt(pictures: described, note: note), schema: schema, pictures: pictures, options: options)
        return try decoded { try SheetResult.decode(data) }
    }

    // MARK: - Double-checking

    static let checkSystem = """
    You are a strict second grader checking a worksheet answer key before a student turns it in. \
    You don't trust the key: you re-read each question from the photos yourself and solve it again \
    from scratch, a different way when you can (plug the answer back in, estimate, work backwards, \
    check units and rounding). You only call an answer confirmed when your own work agrees.
    - Answer only with the JSON the schema asks for.
    """

    /// The answer key so far, short, for Claude to check against.
    static func key(_ questions: [SheetResult.Question]) -> String {
        questions.map { question in
            var line = "\(question.number). \(question.question)\n   Answer: \(question.answer)"
            let work = question.steps.map(\.math).filter { !$0.isEmpty }.joined(separator: "; ")
            if !work.isEmpty { line += "\n   Work: " + work.replacingOccurrences(of: "\n", with: " | ") }
            return line
        }.joined(separator: "\n")
    }

    static let checkFields = """
    - check.verdict: "confirmed" when the key's answer is right as written; "corrected" when the \
    answer, the reading of the question or the work had a mistake (then every other field is the fixed one).
    - check.note: one short sentence: how you checked it ("Plugged x = 3 back in: 9 − 6 − 3 = 0 ✓"), \
    or what was wrong and what's right now ("Was 6√3: √72 = √36·√2, so 6√2").
    """

    /// Re-solves the whole sheet and marks each answer confirmed or corrected.
    @concurrent static func doubleCheck(_ sheet: SheetResult, photos: [CGImage], note: String,
                                        options: ClaudeCLI.Options) async throws -> SheetResult {
        let (pictures, described) = views(of: photos)
        var text = "Double-check this worksheet's answer key.\n\n" + described.joined(separator: "\n") + "\n\n"
        if !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text += "The student's note: \(note)\n\n" }
        text += "The answer key to check:\n" + key(sheet.questions) + "\n\n"
        text += """
        Re-read every question from the photos and solve it again yourself, then compare with the key. \
        Give back every question in order with all its fields filled in (the fixed version when the \
        key was wrong), plus check. If the key missed a question, add it with verdict "corrected" and \
        the note "The key missed this question."\n
        """ + checkFields + "\n" + fields
        let data = try await run(text, schema: sheetSchema(checked: true), pictures: pictures,
                                 options: options, system: checkSystem)
        var checked = try decoded { try SheetResult.decode(data) }
        if checked.subject.isEmpty { checked.subject = sheet.subject }
        return checked
    }

    /// Re-solves one question and marks it confirmed or corrected.
    @concurrent static func doubleCheck(_ question: SheetResult.Question, photos: [CGImage], note: String,
                                        options: ClaudeCLI.Options) async throws -> SheetResult.Question {
        let (pictures, described) = views(of: photos)
        var text = "Double-check one question of this worksheet: question \(question.number).\n\n"
            + described.joined(separator: "\n") + "\n\n"
        if !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text += "The student's note: \(note)\n\n" }
        text += "What the key says:\n" + key([question]) + "\n\n"
        text += """
        Find question \(question.number) in the photos, re-read it exactly, and solve it again yourself, \
        then compare with the key. Give back only that question with all its fields filled in (the \
        fixed version when the key was wrong), plus check.\n
        """ + checkFields + "\n" + fields
        let data = try await run(text, schema: questionSchema(checked: true), pictures: pictures,
                                 options: options, system: checkSystem)
        var checked = try decoded { try decoder.decode(SheetResult.Question.self, from: data) }
        checked.number = question.number
        return checked
    }

    // MARK: - Quick questions

    /// A question the student asked about the sheet, and what Claude said.
    nonisolated struct Exchange: Identifiable, Equatable, Sendable {
        let id = UUID()
        /// The question number it's about, or nil for the whole sheet.
        let about: String?
        let question: String
        var answer: String?
        var failed = false
    }

    static let askSchema = """
    {"type":"object","additionalProperties":false,"required":["answer"],"properties":{"answer":{"type":"string"}}}
    """

    /// Answers a quick question ("how is 6√2 the answer to 6?") about the solved sheet.
    @concurrent static func ask(_ question: String, about number: String?, sheet: SheetResult, photos: [CGImage],
                                earlier: [Exchange], options: ClaudeCLI.Options) async throws -> String {
        // Whole pages only: enough to look something up, and quicker than the close-ups.
        let (pictures, described) = views(of: photos, closeUps: false)
        var text = "A student worked through this worksheet with you and has a quick question.\n\n"
            + described.joined(separator: "\n") + "\n\nThe solved sheet:\n" + key(sheet.questions) + "\n\n"
        let earlier = earlier.suffix(6).filter { $0.answer != nil }
        if !earlier.isEmpty {
            text += "Earlier in this chat:\n" + earlier.map { exchange in
                "Student\(exchange.about.map { " (about question \($0))" } ?? ""): \(exchange.question)\nYou: \(exchange.answer ?? "")"
            }.joined(separator: "\n") + "\n\n"
        }
        if let number, let focus = sheet.questions.first(where: { $0.number == number }) {
            text += "They're asking about question \(number) (\(focus.question)).\n"
        }
        text += """
        Their question: \(question)

        Answer it directly and shortly: 1 to 4 sentences, plain text with Unicode math (x², √, π, ½), \
        no LaTeX and no Markdown. Show the one key line of math when it helps. When they ask how or why \
        something is true, explain the rule behind it simply, like a good tutor would. If their question \
        shows a real mistake in the solved sheet, say so plainly and give the right answer.
        """
        let data = try await run(text, schema: askSchema, pictures: pictures, options: options, system: system)
        guard let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let answer = reply["answer"] as? String else { throw ClaudeCLI.Failure.badAnswer("no answer in the reply") }
        return answer
    }

    // MARK: - Shared

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    /// Each photo whole, plus close-ups of its halves when it's big, and a line saying what each picture is.
    static func views(of photos: [CGImage], closeUps: Bool = true) -> (pictures: [Data], described: [String]) {
        var pictures: [Data] = []
        var described: [String] = []
        for (page, photo) in photos.enumerated() {
            let views = closeUps ? SheetImages.pictures(for: photo) : Array(SheetImages.pictures(for: photo).prefix(1))
            let first = pictures.count + 1
            pictures += views
            let pageName = photos.count > 1 ? "page \(page + 1)" : "the sheet"
            described.append(views.count > 1
                ? "Pictures \(first)–\(first + views.count - 1) are \(pageName): the whole page, then close-ups of its top and bottom halves."
                : "Picture \(first) is \(pageName).")
        }
        if photos.count > 1 {
            described.append("The pages are one worksheet (like its front and back), in this order: number the questions straight through. If a question shows in two photos, list it once.")
        }
        return (pictures, described)
    }

    /// Asks Claude in a scratch folder of its own.
    static func run(_ prompt: String, schema: String, pictures: [Data], options: ClaudeCLI.Options,
                    system: String = SheetEngine.system) async throws -> Data {
        guard !pictures.isEmpty else { throw ClaudeCLI.Failure.badAnswer("no photo could be read") }
        try Task.checkCancellation()
        let job = FileManager.default.temporaryDirectory.appendingPathComponent("DeltaMathAssistant/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: job) }
        return try await ClaudeCLI.ask(prompt, schema: schema, pictures: pictures, in: job, options: options, system: system)
    }

    /// Turns a JSON error into "Claude's answer didn't make sense".
    static func decoded<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch {
            throw ClaudeCLI.Failure.badAnswer(error.localizedDescription)
        }
    }
}

/// Getting photos ready to send.
nonisolated enum SheetImages {

    /// The picture in `data` (HEIC, JPEG, PNG…), turned upright, at most `maxSide` pixels long.
    static func load(_ data: Data, maxSide: Int = 3000) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,   // follow the photo's orientation
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The whole page, and when it's big, close-ups of its two halves along the long side
    /// (overlapping a little, so no line is cut in two), as JPEG.
    static func pictures(for image: CGImage, side: Int = 1800) -> [Data] {
        var result: [Data] = []
        if let whole = jpeg(scaled(image, maxSide: side)) { result.append(whole) }
        let width = image.width, height = image.height
        guard max(width, height) > side + side / 4 else { return result }
        let tall = height >= width
        let long = tall ? height : width
        let half = Int(Double(long) * 0.55)
        for start in [0, long - half] {
            let rect = tall ? CGRect(x: 0, y: start, width: width, height: half)
                            : CGRect(x: start, y: 0, width: half, height: height)
            if let part = image.cropping(to: rect), let data = jpeg(scaled(part, maxSide: side)) {
                result.append(data)
            }
        }
        return result
    }

    static func scaled(_ image: CGImage, maxSide: Int) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > maxSide else { return image }
        let scale = Double(maxSide) / Double(longest)
        let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    static func jpeg(_ image: CGImage, quality: Double = 0.85) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
