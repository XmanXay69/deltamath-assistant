//
//  AnswerTyper.swift
//  Types the answers into DeltaMath's answer boxes, only when you ask it to.
//
//  It uses AutoWriter's own pieces: Keyboard (key presses and ⌘A/⌘C),
//  Windows (is the DeltaMath window still in front?), Clipboard (saved and
//  put back) and HotKeys (Esc stops it). For each box:
//
//    1. Checks the DeltaMath window is in front and the cursor is inside the
//       page, not in the address bar. You click the first box yourself.
//    2. Looks inside the box (⌘A, ⌘C): if it copied a whole page, the cursor
//       isn't in a box, so it stops. If the box has something in it, that's cleared.
//    3. Types the answer with MathKeys' key plan (exponents, fractions, roots).
//    4. Reads the box back (⌘A, ⌘C; DeltaMath's boxes copy their contents as
//       LaTeX) and checks it means the same as the answer. If not, it clears
//       the box and tries the simpler way of typing once.
//    5. Presses Tab to go to the next box and checks it landed in an empty one.
//
//  It never presses Return or clicks Submit: you check the boxes and submit
//  (with Auto mode on, the Assistant clicks Submit after a run where every box
//  read back right). It stops the moment the DeltaMath window loses focus, a key
//  is held down for too long, or you press Esc.
//

import AppKit
import Carbon.HIToolbox
import Combine

nonisolated struct EntrySettings: Equatable, Sendable {
    /// Pause between key presses (seconds). DeltaMath's boxes rebuild the
    /// formula on every key, so a little time per key keeps them in step.
    var keyDelay = 0.035
    /// Read every box back after typing and compare it with the answer.
    var readBack = true
    /// Press Tab to move to the next box (otherwise you click each box yourself).
    var autoAdvance = true
    /// Clear a box that already has something in it.
    var replaceExisting = true
    /// Auto mode clicks Submit right after (only changes the message at the end).
    var submitsAfter = false
}

/// How one box went.
nonisolated struct BoxEntry: Equatable, Sendable {
    var index: Int
    var answer: String       // the LaTeX that was meant to go in
    var shown: String        // what the box showed afterwards ("" if it wasn't read back)
    var style: EntryStyle
    var matched: Bool?       // nil when read-back is off
}

@MainActor
final class AnswerTyper: ObservableObject {

    enum State: Equatable {
        case idle
        case working(String)           // "Typing box 1 of 2"
        case finished(String)          // all boxes in and checked
        case needsYou(String)          // stopped safely; you need to do something (click a box…)
        case failed(String)

        var isWorking: Bool { if case .working = self { return true } else { return false } }
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var entries: [BoxEntry] = []
    /// The box to continue with next time (after you clicked it yourself).
    @Published private(set) var nextBox = 0

    /// How a dropdown went when the typer picks it itself (Positive Physics).
    enum DropdownPick { case picked(String), failed(String) }
    /// Set for Positive Physics: Tab onto each dropdown and let this open it and pick
    /// the answer (it gets the box's index). Nil: dropdowns were set by clicking first.
    var pickDropdown: ((Int, Analysis.AnswerBox) async -> DropdownPick)?
    /// Boxes already right (a retry after a wrong answer): passed over with Tab, not retyped.
    var leaveAsIs: Set<Int> = []

    private let keyboard = Keyboard()
    private var task: Task<Void, Never>?
    private var stopRequested = false

    /// Starts over for a new question.
    func reset() {
        stop()
        state = .idle
        entries = []
        nextBox = 0
    }

    /// Presses Esc in the page (to close an open menu) without it stopping the typing:
    /// while typing, Esc is this app's stop key and never reaches the page.
    func pressEscapeInPage() async {
        let typing = task != nil
        if typing { HotKeys.shared.unregister(HotKeys.escape) }
        keyboard.pressKey(CGKeyCode(kVK_Escape))
        try? await Task.sleep(for: .milliseconds(150))
        if typing { HotKeys.shared.register(HotKeys.escape) { [weak self] in self?.stop() } }
    }

    func stop() {
        guard task != nil else { return }
        stopRequested = true
        task?.cancel()
    }

    /// Types `boxes` into the DeltaMath window, starting at `nextBox`.
    /// `startAt`: the box the cursor is in (Auto mode clicks into the first box you type into).
    /// Dropdowns are set by clicking (the Assistant does that first); typing passes over them with Tab.
    func enter(_ boxes: [Analysis.AnswerBox], into target: WindowInfo, settings: EntrySettings,
               bringToFront: Bool, startAt: Int? = nil, onDone: @escaping (AnswerTyper) -> Void = { _ in }) {
        guard task == nil, !boxes.isEmpty else { onDone(self); return }
        if let startAt {
            nextBox = startAt
            entries = []
        }
        if nextBox >= boxes.count {
            nextBox = 0
            entries = []
        }
        stopRequested = false
        state = .working("Getting ready…")
        HotKeys.shared.register(HotKeys.escape) { [weak self] in self?.stop() }
        task = Task {
            let saved = Clipboard.save()
            await run(boxes, target: target, settings: settings, bringToFront: bringToFront)
            Clipboard.restore(saved)
            HotKeys.shared.unregister(HotKeys.escape)
            task = nil
            onDone(self)
        }
    }

    // MARK: - The steps

    private func run(_ boxes: [Analysis.AnswerBox], target: WindowInfo, settings: EntrySettings, bringToFront: Bool) async {
        if bringToFront {
            // You pressed the button in this app: give the focus back to DeltaMath.
            // The browser puts the cursor back in the box you clicked last.
            Windows.bringToFront(target)
            try? await Task.sleep(for: .milliseconds(450))
        }
        guard await waitUntilReady(target) else { return }

        let first = nextBox
        for index in first..<boxes.count {
            let name = boxes.count > 1 ? "box \(index + 1) of \(boxes.count)" : "the answer"

            // Already right from the last try: just move past it.
            if leaveAsIs.contains(index) {
                if index > first {
                    guard settings.autoAdvance, await safeToType(target) else { nextBox = index; return }
                    keyboard.pressKey(CGKeyCode(kVK_Tab))
                    guard await nap(0.15) else { return }
                }
                entries.removeAll { $0.index == index }
                entries.append(BoxEntry(index: index, answer: boxes[index].answerLatex, shown: boxes[index].answerLatex,
                                        style: .plainText, matched: true))
                continue
            }

            // A dropdown: already set by clicking. Tab onto it, so the next Tab reaches the next box.
            if boxes[index].isDropdown {
                if index > first {
                    guard settings.autoAdvance, await safeToType(target) else { nextBox = index; return }
                    keyboard.pressKey(CGKeyCode(kVK_Tab))
                    guard await nap(0.2) else { return }
                }
                if let pickDropdown {
                    // Positive Physics: open it from the keyboard and pick the answer now.
                    state = .working("Picking \(name)…")
                    guard await safeToType(target) else { nextBox = index; return }
                    switch await pickDropdown(index, boxes[index]) {
                    case .picked(let shown):
                        entries.removeAll { $0.index == index }
                        entries.append(BoxEntry(index: index, answer: boxes[index].answerLatex, shown: shown,
                                                style: .plainText, matched: true))
                    case .failed(let message):
                        nextBox = index
                        state = .failed(message)
                        return
                    }
                    guard await nap(0.15) else { return }
                    continue
                }
                entries.removeAll { $0.index == index }
                entries.append(BoxEntry(index: index, answer: boxes[index].answerLatex, shown: boxes[index].answerLatex,
                                        style: .plainText, matched: true))
                continue
            }

            // Moving on to the next box (not for the first box of this run: you clicked that one).
            if index > first {
                guard settings.autoAdvance else {
                    nextBox = index
                    state = .needsYou("Box \(index) is in. Click box \(index + 1), then press Enter Answer again.")
                    return
                }
                keyboard.pressKey(CGKeyCode(kVK_Tab))
                guard await nap(0.25) else { return }
            }

            // 1. The cursor must be inside the page.
            if case .outsidePage(let place) = FocusInspector.place(pid: target.pid) {
                nextBox = index
                state = .needsYou("The cursor is in \(place). Click into \(name) on the DeltaMath page, then press Enter Answer.")
                return
            }

            // 2. What's in the box now?
            guard let before = await copyBox(target) else { return }
            if looksLikePage(before) {
                nextBox = index
                state = .needsYou(index == first
                    ? "The cursor isn't in an answer box. Click into \(name), then press Enter Answer."
                    : "Tab didn't land in the next answer box. Click into \(name), then press Enter Answer.")
                return
            }
            if index > first, let previous = entries.last, !before.isEmpty,
               Verifier.latexMatches(before, previous.answer) {
                nextBox = index
                state = .needsYou("Tab stayed in the same box. Click into \(name), then press Enter Answer.")
                return
            }
            if !before.isEmpty {
                guard settings.replaceExisting else {
                    nextBox = index
                    state = .needsYou("\(name.capitalizedFirst) already has something in it. Clear it, or turn on \"Clear boxes before typing\".")
                    return
                }
                guard await clearBox(target) else { return }
            }

            // 3 and 4. Type it, read it back, and try the other way if it came out wrong.
            // Several solutions ("-1, \frac{7}{4}") go one per box: see typeList.
            let box = boxes[index]
            let pieces = MathKeys.listPieces(box.answerLatex)
            let typed = pieces.count > 1
                ? await typeList(pieces, whole: box.answerLatex, index: index, name: name, target: target,
                                 settings: settings, isLast: index == boxes.count - 1)
                : await typeChecked(box.answerLatex, index: index, name: name, target: target, settings: settings)
            guard let entry = typed else { return }
            entries.removeAll { $0.index == index }
            entries.append(entry)
            if entry.matched == false {
                nextBox = index
                if case .failed = state { return }   // typeList said what went wrong
                let shown = entry.shown.isEmpty ? "nothing" : "“\(entry.shown)”"
                state = .failed("\(name.capitalizedFirst) shows \(shown) instead of the answer. Fix it by hand, or click it and press Enter Answer to try again.")
                return
            }
        }
        nextBox = boxes.count
        let checked = settings.readBack ? " and checked" : ""
        let next = settings.submitsAfter ? "Submitting…" : (boxes.count > 1 ? "Look them over, then submit." : "Look it over, then submit.")
        state = .finished(boxes.count > 1 ? "All \(boxes.count) answers typed\(checked). \(next)" : "Answer typed\(checked). \(next)")
    }

    /// Types one answer into the box the cursor is in, reads it back, and once tries
    /// the simpler way if it came out wrong. Nil when the run was stopped.
    private func typeChecked(_ latex: String, index: Int, name: String, target: WindowInfo,
                             settings: EntrySettings) async -> BoxEntry? {
        var styles: [EntryStyle]
        if case .textBox = FocusInspector.place(pid: target.pid) {
            styles = [.plainText, .mathBasic]
        } else {
            styles = [.mathCommands, .mathBasic]
        }
        if !settings.readBack { styles = [styles[0]] }

        var entry: BoxEntry?
        for (attempt, style) in styles.enumerated() {
            state = .working("Typing \(name)\(attempt > 0 ? " again, the simpler way" : "")…")
            if attempt > 0 {
                guard await clearBox(target) else { return nil }
            }
            guard await type(MathKeys.keys(forLatex: latex, style: style), target: target,
                             delay: settings.keyDelay) else { return nil }
            guard settings.readBack else {
                return BoxEntry(index: index, answer: latex, shown: "", style: style, matched: nil)
            }
            state = .working("Checking \(name)…")
            guard let shown = await copyBox(target) else { return nil }
            let matched = !shown.isEmpty && !looksLikePage(shown) && Verifier.latexMatches(shown, latex)
            entry = BoxEntry(index: index, answer: latex, shown: shown, style: style, matched: matched)
            if matched { break }
        }
        return entry
    }

    /// Several solutions for one box ("Solve for all values of x": -1, \frac{7}{4}).
    /// On DeltaMath, a comma in that box adds a new box (like Additional Solution) and moves
    /// the cursor into it, so each solution is typed and checked in a box of its own.
    /// In a box that keeps the comma, the rest is typed there and the whole box is checked.
    private func typeList(_ pieces: [String], whole: String, index: Int, name: String, target: WindowInfo,
                          settings: EntrySettings, isLast: Bool) async -> BoxEntry? {
        var shown: [String] = []
        var style = EntryStyle.mathCommands
        for (k, piece) in pieces.enumerated() {
            let part = "solution \(k + 1) of \(pieces.count)"
            if k > 0 {
                guard await type([.text(",")], target: target, delay: settings.keyDelay), await nap(0.35) else { return nil }
                guard let now = await copyBox(target) else { return nil }
                if looksLikePage(now) {
                    state = .failed("After \(shown.joined(separator: ", ")), the comma didn't go to a new answer box. Click Additional Solution and type \(pieces[k...].joined(separator: ", ")) yourself.")
                    return BoxEntry(index: index, answer: whole, shown: shown.joined(separator: ", "), style: style, matched: false)
                }
                if now.hasSuffix(",") {
                    // An ordinary box: the comma stayed in it. The rest goes here too.
                    let rest = pieces[k...].joined(separator: ",")
                    guard await type(MathKeys.keys(forLatex: rest, style: style), target: target,
                                     delay: settings.keyDelay) else { return nil }
                    guard settings.readBack else {
                        return BoxEntry(index: index, answer: whole, shown: "", style: style, matched: nil)
                    }
                    guard let all = await copyBox(target) else { return nil }
                    if Verifier.latexMatches(all, whole) {
                        return BoxEntry(index: index, answer: whole, shown: all, style: style, matched: true)
                    }
                    guard await clearBox(target) else { return nil }
                    return await typeChecked(whole, index: index, name: name, target: target, settings: settings)
                }
                if let last = shown.last, !now.isEmpty, Verifier.latexMatches(now, last) {
                    // Still the same box: the comma did nothing (don't clear the solution just typed).
                    state = .failed("The comma didn't make a new box after \(shown.joined(separator: ", ")). Click Additional Solution and type \(pieces[k...].joined(separator: ", ")) yourself.")
                    return BoxEntry(index: index, answer: whole, shown: shown.joined(separator: ", "), style: style, matched: false)
                }
                if !now.isEmpty {
                    guard await clearBox(target) else { return nil }   // a box left from an earlier try
                }
            }
            guard let one = await typeChecked(piece, index: index, name: "\(name), \(part)", target: target,
                                              settings: settings) else { return nil }
            style = one.style
            if one.matched == false {
                let seen = one.shown.isEmpty ? "nothing" : "“\(one.shown)”"
                state = .failed("\(name.capitalizedFirst), \(part), shows \(seen) instead of \(piece). Fix it by hand, or click it and press Enter Answer to try again.")
                return BoxEntry(index: index, answer: whole, shown: one.shown, style: one.style, matched: false)
            }
            shown.append(one.shown.isEmpty ? piece : one.shown)
        }
        if isLast { guard await clearLeftoverBoxes(target) else { return nil } }
        return BoxEntry(index: index, answer: whole, shown: shown.joined(separator: ", "), style: style,
                        matched: settings.readBack ? true : nil)
    }

    /// Solution boxes after the last one typed still holding an earlier try's answers: cleared,
    /// so they aren't submitted. Tab goes on until it leaves the boxes (Submit Answer is next).
    private func clearLeftoverBoxes(_ target: WindowInfo) async -> Bool {
        for _ in 0..<4 {
            guard await safeToType(target) else { return false }
            keyboard.pressKey(CGKeyCode(kVK_Tab))
            guard await nap(0.2) else { return false }
            switch FocusInspector.place(pid: target.pid) {
            case .mathBox, .textBox, .unknown: break
            default: return true   // past the boxes (a button, the page)
            }
            guard let now = await copyBox(target) else { return false }
            if looksLikePage(now) { return true }
            if !now.isEmpty { guard await clearBox(target) else { return false } }
        }
        return true
    }

    /// Presses the keys of a plan, checking before every key that it's still safe.
    private func type(_ keys: [EntryKey], target: WindowInfo, delay: Double) async -> Bool {
        for key in keys {
            switch key {
            case .text(let text):
                for character in text {
                    guard await safeToType(target) else { return false }
                    keyboard.send(.text(String(character)))
                    guard await nap(delay) else { return false }
                }
            case .space:
                guard await safeToType(target) else { return false }
                keyboard.pressKey(CGKeyCode(kVK_Space))
                guard await nap(delay + 0.08) else { return false }   // finishes a command: let the box build it
            case .right:
                guard await safeToType(target) else { return false }
                keyboard.pressKey(Keyboard.rightArrow)
                guard await nap(delay) else { return false }
            case .left:
                guard await safeToType(target) else { return false }
                keyboard.pressKey(CGKeyCode(kVK_LeftArrow))
                guard await nap(delay) else { return false }
            case .backspace:
                guard await safeToType(target) else { return false }
                keyboard.pressKey(CGKeyCode(kVK_Delete))
                guard await nap(delay) else { return false }
            case .tab:
                guard await safeToType(target) else { return false }
                keyboard.pressKey(CGKeyCode(kVK_Tab))
                guard await nap(delay) else { return false }
            }
        }
        return await nap(0.15)
    }

    /// Selects everything in the box, copies it, and moves the cursor back to the end.
    /// Returns "" for an empty box, or nil if the run was stopped.
    private func copyBox(_ target: WindowInfo) async -> String? {
        guard await safeToType(target) else { return nil }
        let pasteboard = NSPasteboard.general
        let before = pasteboard.changeCount
        keyboard.pressShortcut("a")
        guard await nap(0.08) else { return nil }
        keyboard.pressShortcut("c")
        guard await nap(0.18) else { return nil }
        let copied = pasteboard.changeCount != before ? (pasteboard.string(forType: .string) ?? "") : ""
        keyboard.pressKey(Keyboard.rightArrow)   // deselect, cursor to the end
        guard await nap(0.06) else { return nil }
        return copied.trimmingCharacters(in: .whitespaces)
    }

    private func clearBox(_ target: WindowInfo) async -> Bool {
        guard await safeToType(target) else { return false }
        keyboard.pressShortcut("a")
        guard await nap(0.08) else { return false }
        keyboard.pressKey(CGKeyCode(kVK_Delete))
        return await nap(0.12)
    }

    /// Text copied from a whole page (not one box): several lines, very long, or a web address.
    private func looksLikePage(_ text: String) -> Bool {
        text.contains("\n") || text.count > 250 || text.contains("://") || text.hasPrefix("www.")
            || text.localizedCaseInsensitiveContains("deltamath.com")
    }

    // MARK: - Safety

    /// Waits up to 3 seconds for the window to be in front and the keys to be let go.
    private func waitUntilReady(_ target: WindowInfo) async -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if stopRequested { state = .needsYou("Stopped."); return false }
            if Windows.check(target) == .ready && Keyboard.heldModifiers == nil { return true }
            guard await nap(0.1) else { return false }
        }
        if case .notReady(let reason) = Windows.check(target) {
            state = .needsYou("\(reason). Click into the answer box in DeltaMath, then press Enter Answer.")
        } else if let keys = Keyboard.heldModifiers {
            state = .needsYou("\(keys) is held down. Let go of it (or press and release it once), then try again.")
        }
        return false
    }

    /// Checked before every key: same window, same tab, no keys held down, not stopped.
    private func safeToType(_ target: WindowInfo) async -> Bool {
        if stopRequested || Task.isCancelled { state = .needsYou("Stopped. Nothing else was typed."); return false }
        if case .notReady(let reason) = Windows.check(target) {
            state = .needsYou("Stopped: \(reason). Nothing else was typed.")
            return false
        }
        // Wait (up to 2 seconds) while you hold ⌘, ⌥, ⌃ or ⇧, so a typed letter can't become a shortcut.
        var waited = 0.0
        while let keys = Keyboard.heldModifiers {
            guard waited < 2 else {
                state = .needsYou("\(keys) is held down. Let go of it (or press and release it once), then try again.")
                return false
            }
            guard await nap(0.05) else { return false }
            waited += 0.05
        }
        return true
    }

    private func nap(_ seconds: Double) async -> Bool {
        do {
            try await Task.sleep(for: .seconds(seconds))
        } catch {
            state = .needsYou("Stopped. Nothing else was typed.")
            return false
        }
        if stopRequested { state = .needsYou("Stopped. Nothing else was typed."); return false }
        return true
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
