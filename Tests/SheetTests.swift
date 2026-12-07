import CoreGraphics
import Foundation
import Testing

/// The Physical tab: reading Claude's answer for a sheet, and getting photos ready.
@Suite struct SheetTests {
    @Test func decodesASolvedSheet() throws {
        let json = """
        {"readable":true,"unreadable_reason":"","subject":"Algebra 2","questions":[
         {"number":"1","question":"Solve 2x = 6","answer":"x = 3","answer_latex":"x=3",
          "steps":[{"title":"Divide","math":"x = 6/2","explanation":"Undo the 2."}],
          "on_paper":["2x = 6","x = 6/2","Answer: x = 3"],"tip":"Box it","confidence":"high","unclear":""}]}
        """
        let sheet = try SheetResult.decode(Data(json.utf8))
        #expect(sheet.questions.count == 1)
        #expect(sheet.questions[0].onPaper.last == "Answer: x = 3")
        #expect(sheet.questions[0].answerLatex == "x=3")
        #expect(sheet.answerList == "1. x = 3")
        #expect(sheet.questions[0].check == nil)
    }

    @Test func doubleCheckSchemasAreValidJSON() throws {
        for checked in [false, true] {
            let schema = try #require(JSONSerialization.jsonObject(with: Data(SheetEngine.sheetSchema(checked: checked).utf8)) as? [String: Any])
            let questions = try #require((schema["properties"] as? [String: Any])?["questions"] as? [String: Any])
            let required = try #require((questions["items"] as? [String: Any])?["required"] as? [String])
            #expect(required.contains("check") == checked)
            _ = try JSONSerialization.jsonObject(with: Data(SheetEngine.questionSchema(checked: checked).utf8))
        }
        _ = try JSONSerialization.jsonObject(with: Data(SheetEngine.askSchema.utf8))
    }

    @Test func decodesADoubleCheckedQuestion() throws {
        let json = """
        {"number":"6","question":"Simplify √72","answer":"6√2","answer_latex":"","steps":[],
         "on_paper":["Answer: 6√2"],"tip":"","confidence":"high","unclear":"",
         "check":{"verdict":"corrected","note":"Was 6√3: √72 = √36·√2."}}
        """
        let question = try SheetEngine.decoder.decode(SheetResult.Question.self, from: Data(json.utf8))
        #expect(question.check?.verdict == .corrected)
        #expect(SheetEngine.key([question]).contains("6. Simplify √72"))
    }

    @Test func bigPhotosAlsoGetCloseUps() throws {
        func blank(_ width: Int, _ height: Int) throws -> CGImage {
            let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            return try #require(context.makeImage())
        }
        #expect(SheetImages.pictures(for: try blank(1275, 1650)).count == 1)
        let phone = SheetImages.pictures(for: try blank(3024, 4032))
        #expect(phone.count == 3)
        #expect(phone.allSatisfy { $0.starts(with: [0xFF, 0xD8]) })
    }
}
