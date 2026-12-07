//
//  SolutionPanel.swift
//  The right side of the window, top to bottom:
//    1. the topic, how confident the app is, and whether it's verified,
//    2. the answer (each box, the right choice, or what to plot),
//    3. Enter Answer: types it into DeltaMath when you ask,
//    4. how DeltaMath wants it entered,
//    5. the solution, step by step,
//    6. what the app checked by itself.
//

import SwiftUI

struct SolutionPanel: View {
    @ObservedObject var assistant: Assistant

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if let solution = assistant.shownSolution, solution.analysis.readable, solution.analysis.isMathQuestion {
                    if assistant.isShowingHistory { historyBanner }
                    header(solution)
                    answerCard(solution)
                    if !solution.analysis.answerFormat.isEmpty || !solution.verification.formatNotes.isEmpty {
                        formatCard(solution)
                    }
                    if !solution.analysis.ambiguities.trimmingCharacters(in: .whitespaces).isEmpty {
                        warning(solution.analysis.ambiguities)
                    }
                    stepsCard(solution)
                    verificationCard(solution)
                } else {
                    placeholder
                }
            }
            .animation(.smooth(duration: 0.35), value: assistant.shownSolution?.analysis.questionLatex)
        }
        .scrollIndicators(.automatic)
    }

    // MARK: - Empty state

    private var placeholder: some View {
        Card {
            VStack(spacing: 12) {
                Image(systemName: assistant.isAnalyzing ? "function" : "sparkles")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(Theme.accent)
                    .pulsing(assistant.isAnalyzing)
                Text(assistant.isAnalyzing ? "Solving…" : "No solution yet")
                    .font(.system(size: 16, weight: .semibold))
                Text(placeholderText)
                    .scaledFont(13)
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
        }
    }

    private var placeholderText: String {
        if assistant.isAnalyzing {
            return assistant.preferences.secondSolve
                ? "It solves the question twice, separately, and checks the math itself. Accuracy first, so this can take half a minute."
                : "Reading the question and checking the math."
        }
        if assistant.watched == nil { return "Choose the \(assistant.preferences.site.name) window to start." }
        if case .unreadable(let reason) = assistant.activity { return reason }
        return "Questions are solved as they appear. Press Analyze Now to solve what's on screen."
    }

    private var historyBanner: some View {
        HStack {
            Image(systemName: "clock.arrow.circlepath")
            Text("From your history")
            Spacer()
            Button("Back to Live Question") { assistant.shownHistoryID = nil }
                .buttonStyle(.dm)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(Theme.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - 1. Header

    private func header(_ solution: Solution) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Chip(text: solution.analysis.topic.rawValue)
            Text([solution.analysis.course, solution.analysis.subtopic].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
            Spacer()
            ConfidenceMeter(confidence: solution.confidence)
            verifiedBadge(solution)
        }
        .padding(.horizontal, 4)
    }

    private func verifiedBadge(_ solution: Solution) -> some View {
        let verified = solution.isVerified
        return Label(verified ? "Verified" : "Not verified", systemImage: verified ? "checkmark.seal.fill" : "exclamationmark.circle")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(verified ? Theme.green : Theme.orange)
            .help(solution.reasons.joined(separator: "\n"))
    }

    // MARK: - 2 and 3. The answer

    private func answerCard(_ solution: Solution) -> some View {
        let analysis = solution.analysis
        return Card(padding: EdgeInsets(top: 14, leading: 18, bottom: 16, trailing: 18)) {
            HStack {
                Caption("Answer")
                Spacer()
                if let feedback = assistant.isShowingHistory ? nil : assistant.current?.feedback {
                    Chip(text: feedback.label, tint: feedback == .accepted ? Theme.green : Theme.red)
                }
            }
            if !analysis.choices.isEmpty && [.multipleChoice, .selectAll, .dropdown].contains(analysis.answerKind) {
                choices(analysis)
            } else if analysis.answerKind == .graph {
                Text(analysis.graphInstructions.isEmpty ? analysis.finalAnswer : analysis.graphInstructions)
                    .scaledFont(15)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if analysis.boxes.isEmpty {
                    Text(analysis.finalAnswer)
                        .scaledFont(18, .semibold)
                        .textSelection(.enabled)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(analysis.boxes.enumerated()), id: \.offset) { index, box in
                            boxRow(box, index: index, count: analysis.boxes.count)
                        }
                    }
                }
            }
            if !assistant.isShowingHistory && !analysis.boxes.isEmpty && analysis.answerKind != .graph {
                Divider().overlay(Theme.border).padding(.vertical, 2)
                entrySection(solution)
            }
            if assistant.preferences.autoMode && !assistant.isShowingHistory {
                autoLine
            }
        }
    }

    /// What Auto mode is doing, or why it left this question to you.
    private var autoLine: some View {
        Label {
            Text(assistant.autoStatus ?? "Auto mode is on.")
        } icon: {
            Image(systemName: "bolt.fill")
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.accent)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func boxRow(_ box: Analysis.AnswerBox, index: Int, count: Int) -> some View {
        let entry = assistant.typer.entries.first { $0.index == index }
        return HStack(alignment: .center, spacing: 10) {
            if count > 1 {
                Text("\(index + 1)")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 18, height: 18)
                    .background(Theme.button, in: Circle())
            }
            if !box.label.isEmpty {
                Text(box.label)
                    .scaledFont(17)
                    .foregroundStyle(Theme.secondary)
            }
            MathText(latex: box.answerLatex, size: 24 * assistant.preferences.textSize.scale)
                .textSelection(.enabled)
            if !box.suffix.isEmpty {
                Text(box.suffix)
                    .scaledFont(17)
                    .foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 8)
            if let entry, let matched = entry.matched {
                Image(systemName: matched ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(matched ? Theme.green : Theme.red)
                    .help(matched ? "Typed and read back from DeltaMath" : "The box shows “\(entry.shown)”")
                    .transition(.scale.combined(with: .opacity))
            }
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Latex.linearText(Latex.parse(box.answerLatex)), forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.dmQuiet)
            .help("Copy “\(Latex.linearText(Latex.parse(box.answerLatex)))”")
        }
        .animation(.smooth, value: entry?.matched)
    }

    private func choices(_ analysis: Analysis) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(analysis.choices.enumerated()), id: \.offset) { _, choice in
                HStack(spacing: 10) {
                    Text(choice.label)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(choice.correct ? .white : Theme.secondary)
                        .frame(width: 22, height: 22)
                        .background(choice.correct ? Theme.accent : Theme.button, in: Circle())
                    Text(choice.text)
                        .scaledFont(14, choice.correct ? .semibold : .regular)
                        .foregroundStyle(choice.correct ? Theme.text : Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if choice.correct {
                        Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(choice.correct ? Theme.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 9))
            }
            Text("Click the highlighted choice in DeltaMath.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
                .padding(.top, 2)
        }
    }

    @ViewBuilder private func entrySection(_ solution: Solution) -> some View {
        let typer = assistant.typer
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if typer.state.isWorking {
                    Button {
                        typer.stop()
                    } label: {
                        Label("Stop Typing", systemImage: "stop.fill")
                    }
                    .buttonStyle(.dm)
                } else {
                    Button {
                        assistant.enterAnswer(confirmed: assistant.current?.entered == true)
                    } label: {
                        Label(entryTitle, systemImage: "keyboard")
                    }
                    .buttonStyle(.dmBig)
                    .disabled(!assistant.canEnter)
                    .frame(maxWidth: 260)
                }
                VStack(alignment: .leading, spacing: 2) {
                    if assistant.preferences.autoMode {
                        Text("Auto mode types and submits answers by itself, and tries again if one is marked wrong.")
                        Text("\(ShortcutText.describe(assistant.preferences.autoShortcut)) turns it off. Esc stops typing.")
                    } else {
                        Text("Click the first answer box in DeltaMath, then press")
                        Text("\(ShortcutText.describe(assistant.preferences.enterShortcut)) there, or this button.")
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondary)
            }
            entryStatus
        }
    }

    private var entryTitle: String {
        if assistant.current?.entered == true { return "Type Again" }
        let typer = assistant.typer
        if typer.nextBox > 0, let count = assistant.current?.solution?.analysis.boxes.count, typer.nextBox < count {
            return "Continue with Box \(typer.nextBox + 1)"
        }
        return "Enter Answer"
    }

    @ViewBuilder private var entryStatus: some View {
        switch assistant.typer.state {
        case .idle:
            EmptyView()
        case .working(let text):
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(text + "  Esc stops.")
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.accent)
        case .finished(let text):
            Label(text, systemImage: "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Theme.green)
        case .needsYou(let text):
            Label(text, systemImage: "hand.point.up.left.fill")
                .font(.system(size: 12))
                .foregroundStyle(Theme.orange)
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let text):
            Label(text, systemImage: "xmark.octagon.fill")
                .font(.system(size: 12))
                .foregroundStyle(Theme.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 4. Format

    private func formatCard(_ solution: Solution) -> some View {
        Card {
            Caption("How to enter it")
            if !solution.analysis.answerFormat.isEmpty {
                Text(solution.analysis.answerFormat)
                    .scaledFont(13)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(solution.verification.formatNotes, id: \.self) { note in
                Label(note, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func warning(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "questionmark.diamond.fill")
                .foregroundStyle(Theme.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Could be read more than one way")
                    .font(.system(size: 12, weight: .semibold))
                Text(text)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(12)
        .background(Theme.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - 5. Steps

    private func stepsCard(_ solution: Solution) -> some View {
        StepsCard(analysis: solution.analysis)
    }

    // MARK: - 6. Checks

    private func verificationCard(_ solution: Solution) -> some View {
        let verification = solution.verification
        return Card {
            Caption("What the app checked")
            ForEach(Array(verification.checks.enumerated()), id: \.offset) { _, result in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: icon(result.outcome))
                        .foregroundStyle(color(result.outcome))
                        .frame(width: 16)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(result.check.description)
                            .font(.system(size: 12, weight: .medium))
                        Text(result.detail)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: agreementIcon(verification.agreement))
                    .foregroundStyle(agreementColor(verification.agreement))
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verification.reconciled ? "Second solve, then a third careful look" : "Independent second solve")
                        .font(.system(size: 12, weight: .medium))
                    Text(verification.agreementDetail)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                }
            }
            Text("Solved in \(Int(solution.seconds.rounded())) s with \(solution.model.isEmpty ? "Claude" : solution.model.capitalized).")
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondary)
        }
    }

    private func icon(_ outcome: CheckResult.Outcome) -> String {
        switch outcome {
        case .passed: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        case .couldNotEvaluate: return "minus.circle"
        }
    }

    private func color(_ outcome: CheckResult.Outcome) -> Color {
        switch outcome {
        case .passed: return Theme.green
        case .failed: return Theme.red
        case .couldNotEvaluate: return Theme.secondary
        }
    }

    private func agreementIcon(_ agreement: Verification.Agreement) -> String {
        switch agreement {
        case .agrees: return "checkmark.circle.fill"
        case .disagrees: return "xmark.circle.fill"
        case .notRun, .unclear: return "minus.circle"
        }
    }

    private func agreementColor(_ agreement: Verification.Agreement) -> Color {
        switch agreement {
        case .agrees: return Theme.green
        case .disagrees: return Theme.red
        case .notRun, .unclear: return Theme.secondary
        }
    }
}

/// The steps, each with its math and a one-line reason. Collapsible.
private struct StepsCard: View {
    let analysis: Analysis
    @State private var expanded = true

    var body: some View {
        Card {
            Button {
                withAnimation(.smooth(duration: 0.25)) { expanded.toggle() }
            } label: {
                HStack {
                    Caption("Solution · \(analysis.method)")
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.secondary)
                        .rotationEffect(.degrees(expanded ? 0 : -90))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(analysis.steps.enumerated()), id: \.offset) { index, step in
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
                                Text(step.explanation)
                                    .scaledFont(12)
                                    .foregroundStyle(Theme.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    HStack(spacing: 6) {
                        Text("Answer:")
                            .foregroundStyle(Theme.secondary)
                        Text(analysis.finalAnswer)
                            .fontWeight(.semibold)
                            .textSelection(.enabled)
                    }
                    .scaledFont(13)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}
