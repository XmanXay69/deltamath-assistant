//
//  PhysicalView.swift
//  The Physical tab, left to right:
//    PHOTOS   the pages of the paper worksheet (drop, choose or paste them), a
//             note for Claude, and Solve Sheet
//    ANSWERS  every question: the answer, the work, and what to write on paper,
//             with Double-check buttons, and a box for quick questions under it
//

import SwiftUI
import UniformTypeIdentifiers

struct PhysicalView: View {
    @ObservedObject var solver: SheetSolver
    let options: ClaudeCLI.Options

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            PhotosPanel(solver: solver, options: options)
                .frame(width: 340)
            AnswersPanel(solver: solver, options: options)
                .frame(minWidth: 420, maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }
}

// MARK: - Photos

private struct PhotosPanel: View {
    @ObservedObject var solver: SheetSolver
    let options: ClaudeCLI.Options
    @State private var dropping = false

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Card {
                    HStack {
                        Caption(solver.photos.count > 1 ? "\(solver.photos.count) pages · read in this order" : "Photos of the sheet")
                        Spacer()
                        if !solver.photos.isEmpty {
                            Button("Clear") { solver.clear() }
                                .buttonStyle(.dmLink)
                                .disabled(solver.isSolving)
                        }
                    }
                    if solver.photos.isEmpty {
                        dropZone
                    } else {
                        thumbnails
                    }
                    HStack(spacing: 8) {
                        Button("Choose Photos…") { choose() }
                            .buttonStyle(.dm)
                        Button("Paste") { solver.paste() }
                            .buttonStyle(.dm)
                            .help("Add a photo or screenshot you copied")
                        Spacer()
                    }
                    .disabled(solver.isSolving || solver.photos.count >= SheetSolver.maxPhotos)
                    if let notice = solver.notice {
                        Text(notice)
                            .scaledFont(12)
                            .foregroundStyle(Theme.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Card {
                    Caption("Note for Claude (optional)")
                    TextField("Like: only the odd ones, or use the quadratic formula", text: $solver.note, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(2...4)
                        .scaledFont(13)
                        .padding(8)
                        .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
                }
                solveButton
                status
            }
        }
        .scrollIndicators(.never)
        .dropDestination(for: URL.self) { urls, _ in
            solver.add(urls: urls)
            return !urls.isEmpty
        } isTargeted: { dropping = $0 }
    }

    private var dropZone: some View {
        Button { choose() } label: {
            VStack(spacing: 8) {
                Image(systemName: "doc.viewfinder")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(dropping ? Theme.accent : Theme.secondary)
                Text("Drop photos of your worksheet here")
                    .scaledFont(13, .medium)
                Text("Front and back? Add both: up to \(SheetSolver.maxPhotos) photos, one per side. Or choose them, or paste a screenshot.")
                    .scaledFont(12)
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(16)
            .frame(maxWidth: .infinity)
            .frame(height: 190)
            .background(dropping ? Theme.accentSoft : Theme.field, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(dropping ? Theme.accent : Theme.border, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var thumbnails: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(Array(solver.photos.enumerated()), id: \.element.id) { index, photo in
                VStack(spacing: 4) {
                    Image(decorative: photo.image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(height: 150)
                        .frame(maxWidth: .infinity)
                        .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(dropping ? Theme.accent : Theme.border))
                        .overlay(alignment: .topTrailing) {
                            Button { solver.remove(photo.id) } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 16))
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.55))
                            }
                            .buttonStyle(.plain)
                            .padding(5)
                            .disabled(solver.isSolving)
                            .help("Remove this page")
                        }
                    HStack(spacing: 2) {
                        if solver.photos.count > 1 {
                            Button { solver.move(photo.id, by: -1) } label: { Image(systemName: "chevron.left") }
                                .disabled(index == 0 || solver.isSolving)
                        }
                        Text("Page \(index + 1)")
                            .scaledFont(11)
                            .foregroundStyle(Theme.secondary)
                            .frame(maxWidth: .infinity)
                        if solver.photos.count > 1 {
                            Button { solver.move(photo.id, by: 1) } label: { Image(systemName: "chevron.right") }
                                .disabled(index == solver.photos.count - 1 || solver.isSolving)
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.secondary)
                }
            }
            if solver.photos.count < SheetSolver.maxPhotos && !solver.isSolving {
                // The next page (the back of the sheet, say).
                Button { choose() } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(.system(size: 18, weight: .medium))
                        Text(solver.photos.count == 1 ? "Add the back\nor another page" : "Add a page")
                            .scaledFont(11)
                            .multilineTextAlignment(.center)
                    }
                    .foregroundStyle(dropping ? Theme.accent : Theme.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 150)
                    .background(dropping ? Theme.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(dropping ? Theme.accent : Theme.border, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Add more photos (drop them here too)")
            }
        }
    }

    @ViewBuilder private var solveButton: some View {
        if solver.isSolving {
            Button { solver.stop() } label: {
                Label("Stop", systemImage: "stop.fill")
            }
            .buttonStyle(.dmBig)
        } else {
            Button { solver.solve(options: options) } label: {
                Label(solver.result == nil ? "Solve Sheet" : "Solve Again", systemImage: "sparkles")
            }
            .buttonStyle(.dmBig)
            .disabled(solver.photos.isEmpty)
        }
    }

    @ViewBuilder private var status: some View {
        switch solver.state {
        case .solving(let since):
            TimelineView(.periodic(from: since, by: 1)) { context in
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading and solving every question… \(clock(context.date.timeIntervalSince(since)))")
                        .scaledFont(12)
                        .foregroundStyle(Theme.secondary)
                    Spacer()
                }
            }
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon.fill")
                .scaledFont(12)
                .foregroundStyle(Theme.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        case .idle:
            if solver.photos.isEmpty {
                EmptyView()
            } else {
                Text("A whole sheet takes a minute or two.")
                    .scaledFont(12)
                    .foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.message = "Choose photos of your worksheet (one per page)"
        panel.prompt = "Add"
        if panel.runModal() == .OK { solver.add(urls: panel.urls) }
    }
}

/// "1:05"
private func clock(_ seconds: Double) -> String {
    let s = max(0, Int(seconds))
    return String(format: "%d:%02d", s / 60, s % 60)
}

/// A spinner and "Double-checking… 0:12", counting up from `since`.
private struct Working: View {
    let text: String
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("\(text) \(clock(context.date.timeIntervalSince(since)))")
                    .scaledFont(12)
                    .foregroundStyle(Theme.secondary)
            }
        }
    }
}

// MARK: - Answers

private struct AnswersPanel: View {
    @ObservedObject var solver: SheetSolver
    let options: ClaudeCLI.Options

    var body: some View {
        if let result = solver.result, !result.questions.isEmpty {
            VStack(spacing: 10) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 12) {
                            header(result, proxy: proxy)
                            ForEach(Array(result.questions.enumerated()), id: \.offset) { index, question in
                                QuestionCard(question: question, solver: solver, options: options)
                                    .id(index)
                            }
                        }
                        .padding(.bottom, 8)
                    }
                    .scrollIndicators(.automatic)
                }
                AskBar(solver: solver, options: options)
            }
        } else {
            Card {
                VStack(spacing: 10) {
                    Image(systemName: solver.isSolving ? "hourglass" : "list.clipboard")
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(Theme.secondary)
                    Text(solver.isSolving ? "Solving the sheet…" : "Answers for a paper worksheet")
                        .scaledFont(15, .semibold)
                    Text(solver.isSolving
                         ? "Every question will show up here with its answer, the work, and what to write on your paper."
                         : "Add photos of the sheet on the left and press Solve Sheet. For every question you get the answer, the work behind it, and exactly what to write on your paper.")
                        .scaledFont(13)
                        .foregroundStyle(Theme.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
            }
        }
    }

    private func header(_ result: SheetResult, proxy: ScrollViewProxy) -> some View {
        Card {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Caption("Sheet")
                    Text(result.subject.isEmpty ? "Worksheet" : result.subject)
                        .scaledFont(15, .semibold)
                    summary(result)
                }
                Spacer()
                if solver.checkingAll != nil {
                    Button("Stop Checking") { solver.stopCheckingAll() }
                        .buttonStyle(.dm)
                } else {
                    Button { solver.checkAll(options: options) } label: {
                        Label("Double-Check All", systemImage: "checkmark.seal")
                    }
                    .buttonStyle(.dm)
                    .disabled(!solver.canCheck || !solver.checking.isEmpty)
                    .help("Claude solves every question again its own way and fixes anything that was wrong")
                }
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(result.answerList, forType: .string)
                } label: {
                    Label("Copy Answers", systemImage: "doc.on.doc")
                }
                .buttonStyle(.dm)
                .help("Copy every answer as a numbered list")
            }
            if let since = solver.checkingAll {
                Working(text: "Double-checking every question (about as long as solving)…", since: since)
            } else if let error = solver.checkErrors[""] {
                Label(error, systemImage: "xmark.octagon.fill")
                    .scaledFont(12)
                    .foregroundStyle(Theme.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(Array(result.questions.enumerated()), id: \.offset) { index, question in
                        Button {
                            withAnimation(.smooth(duration: 0.3)) { proxy.scrollTo(index, anchor: .top) }
                        } label: {
                            Text(question.number)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(tint(question))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(tint(question).opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(question.question)
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }

    /// "7 questions · 6 confirmed · 1 fixed · 41 s"
    private func summary(_ result: SheetResult) -> some View {
        let count = "\(result.questions.count) question\(result.questions.count == 1 ? "" : "s")"
        let time = " · \(Int(solver.seconds.rounded())) s"
        let confirmed = result.questions.filter { $0.check?.verdict == .confirmed }.count
        let fixed = result.questions.filter { $0.check?.verdict == .corrected }.count
        let unsure = result.questions.filter { $0.check == nil && $0.confidence != .high }.count
        let text: String, color: Color
        if confirmed + fixed > 0 {
            text = count + " · \(confirmed) confirmed" + (fixed > 0 ? " · \(fixed) fixed" : "")
                + (confirmed + fixed < result.questions.count ? " · \(result.questions.count - confirmed - fixed) not checked" : "")
            color = fixed > 0 ? Theme.accent : Theme.green
        } else {
            text = count + (unsure > 0 ? " · \(unsure) to double-check" : " · all looked sure") + time
            color = unsure > 0 ? Theme.orange : Theme.secondary
        }
        return Text(text).scaledFont(12).foregroundStyle(color)
    }

    private func tint(_ question: SheetResult.Question) -> Color {
        switch question.check?.verdict {
        case .confirmed: Theme.green
        case .corrected: Theme.accent
        case nil: question.confidence == .high ? Theme.accent : Theme.orange
        }
    }
}

/// One question: its answer, then the work and what to write on paper (each can be folded away).
private struct QuestionCard: View {
    let question: SheetResult.Question
    @ObservedObject var solver: SheetSolver
    let options: ClaudeCLI.Options
    @State private var showWork = true
    @State private var showPaper = true

    var body: some View {
        Card {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(question.number)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 6))
                Text(question.question)
                    .scaledFont(13)
                    .foregroundStyle(Theme.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let check = question.check {
                    Chip(text: check.verdict == .confirmed ? "Checked ✓" : "Fixed",
                         tint: check.verdict == .confirmed ? Theme.green : Theme.accent)
                } else if question.confidence != .high {
                    Chip(text: question.confidence == .medium ? "Not sure" : "Doubtful", tint: Theme.orange)
                }
            }

            HStack(alignment: .center, spacing: 12) {
                Caption("Answer")
                answer
                Spacer(minLength: 8)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(question.answer, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.dmQuiet)
                .help("Copy the answer")
            }
            .padding(.vertical, 2)

            if !question.unclear.isEmpty {
                Label(question.unclear, systemImage: "exclamationmark.triangle.fill")
                    .scaledFont(12)
                    .foregroundStyle(Theme.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let check = question.check, !check.note.isEmpty {
                Label(check.note, systemImage: check.verdict == .confirmed ? "checkmark.seal.fill" : "pencil.circle.fill")
                    .scaledFont(12)
                    .foregroundStyle(check.verdict == .confirmed ? Theme.green : Theme.accent)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            actions

            if !question.steps.isEmpty {
                Divider().overlay(Theme.border)
                section("The work", expanded: $showWork)
                if showWork { work }
            }

            if !question.onPaper.isEmpty {
                Divider().overlay(Theme.border)
                section("Write on paper", expanded: $showPaper)
                if showPaper { paper }
            }
        }
    }

    /// Double-check and Ask buttons.
    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            if let since = solver.checking[question.number] {
                Working(text: "Double-checking…", since: since)
            } else {
                Button { solver.check(question.number, options: options) } label: {
                    Label(question.check == nil ? "Double-check" : "Check Again", systemImage: "checkmark.seal")
                }
                .buttonStyle(.dm)
                .disabled(!solver.canCheck)
                .help("Claude solves this question again its own way and fixes it if it was wrong")
            }
            Button { solver.focusAsk(about: question.number) } label: {
                Label("Ask About This", systemImage: "questionmark.bubble")
            }
            .buttonStyle(.dm)
            .help("Ask a quick question about this one, like how a step works")
            Spacer()
        }
        if let error = solver.checkErrors[question.number] {
            Label(error, systemImage: "xmark.octagon.fill")
                .scaledFont(12)
                .foregroundStyle(Theme.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var answer: some View {
        // Drawn as math only when it has fractions, roots or exponents to draw; the plain answer
        // already reads well otherwise ("$1,240.50", "C) x² + 8x + 16").
        let latex = question.answerLatex.trimmingCharacters(in: .whitespaces)
        let drawn = ["\\frac", "\\sqrt", "^"].contains { latex.contains($0) } && !latex.contains("\\$")
        if drawn, latex.count <= 70 {
            // "x=-1 \text{ or } x=\frac{7}{4}": each part drawn, with the word between kept as words.
            let parts = latex.split(separator: /\\text\{\s*(or|and|,)\s*\}/).map(String.init)
            HStack(spacing: 10) {
                ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                    if index > 0 {
                        Text(latex.contains("{ and }") ? "and" : "or")
                            .scaledFont(15)
                            .foregroundStyle(Theme.secondary)
                    }
                    MathText(latex: part.trimmingCharacters(in: .whitespaces), size: 20)
                }
            }
            .textSelection(.enabled)
        } else {
            Text(question.answer)
                .scaledFont(17, .semibold)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func section(_ title: String, expanded: Binding<Bool>) -> some View {
        Button {
            withAnimation(.smooth(duration: 0.2)) { expanded.wrappedValue.toggle() }
        } label: {
            HStack {
                Caption(title)
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.secondary)
                    .rotationEffect(.degrees(expanded.wrappedValue ? 0 : -90))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var work: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(question.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .top, spacing: 12) {
                    Text("\(index + 1)")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 22, height: 22)
                        .background(Theme.accentSoft, in: Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        Text(step.title)
                            .scaledFont(13, .semibold)
                        if !step.math.isEmpty {
                            Text(step.math)
                                .scaledFont(15, design: .serif)
                                .textSelection(.enabled)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
                        }
                        if !step.explanation.isEmpty {
                            Text(step.explanation)
                                .scaledFont(12)
                                .foregroundStyle(Theme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .transition(.opacity)
    }

    /// The lines to write, as they'd sit on the paper, with the answer line stressed.
    private var paper: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(question.onPaper.enumerated()), id: \.offset) { _, line in
                    let isAnswer = line.hasPrefix("Answer:")
                    Text(line)
                        .scaledFont(15, isAnswer ? .semibold : .regular, design: .serif)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, isAnswer ? 8 : 0)
                        .padding(.vertical, isAnswer ? 4 : 0)
                        .overlay {
                            if isAnswer { RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.text.opacity(0.6)) }
                        }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
            if !question.tip.isEmpty {
                Label(question.tip, systemImage: "lightbulb")
                    .scaledFont(12)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .transition(.opacity)
    }
}

// MARK: - Quick questions

/// Under the answers: quick questions ("how is √72 = 6√2?") and Claude's short answers.
private struct AskBar: View {
    @ObservedObject var solver: SheetSolver
    let options: ClaudeCLI.Options
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        Card(padding: EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)) {
            if !solver.chat.isEmpty {
                HStack {
                    Caption("Quick questions")
                    Spacer()
                    Button("Clear") { solver.clearChat() }
                        .buttonStyle(.dmLink)
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(solver.chat) { exchange in
                                ExchangeView(exchange: exchange)
                                    .id(exchange.id)
                            }
                        }
                        .padding(.trailing, 6)
                    }
                    .frame(maxHeight: 210)
                    .fixedSize(horizontal: false, vertical: true)
                    .onChange(of: solver.chat) { _ in
                        withAnimation { proxy.scrollTo(solver.chat.last?.id, anchor: .bottom) }
                    }
                }
            }
            HStack(alignment: .center, spacing: 8) {
                if let about = solver.askAbout {
                    Button { solver.askAbout = nil } label: {
                        HStack(spacing: 4) {
                            Text("About \(about)")
                            Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Theme.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Ask about the whole sheet instead")
                }
                TextField(solver.askAbout == nil ? "Ask a quick question, like: how is √72 = 6√2?"
                                                 : "Ask about question \(solver.askAbout ?? ""), like: how is that the answer?",
                          text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...4)
                    .scaledFont(13)
                    .focused($focused)
                    .onSubmit(send)
                if solver.isAsking {
                    Button { solver.stopAsking() } label: {
                        Image(systemName: "stop.circle.fill").font(.system(size: 20))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.secondary)
                    .help("Stop")
                } else {
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 20))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(canSend ? Theme.accent : Theme.secondary.opacity(0.6))
                    .disabled(!canSend)
                    .help("Ask")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.field, in: RoundedRectangle(cornerRadius: 10))
        }
        .onChange(of: solver.askFocus) { _ in focused = true }
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !solver.isAsking && !solver.photos.isEmpty
    }

    private func send() {
        guard canSend else { return }
        solver.ask(draft, options: options)
        draft = ""
    }
}

private struct ExchangeView: View {
    let exchange: SheetEngine.Exchange

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let about = exchange.about {
                    Text(about)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 5))
                }
                Text(exchange.question)
                    .scaledFont(13, .semibold)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let answer = exchange.answer {
                Text(answer)
                    .scaledFont(13)
                    .foregroundStyle(exchange.failed ? Theme.red : Theme.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Thinking…")
                        .scaledFont(12)
                        .foregroundStyle(Theme.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
