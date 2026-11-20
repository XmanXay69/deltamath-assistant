//
//  HistoryPanel.swift
//  Every question solved, newest first. Click one to see its solution
//  again; search by words in the question, the answer or the topic.
//

import SwiftData
import SwiftUI

struct HistoryPanel: View {
    @Bindable var assistant: Assistant
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \HistoryItem.date, order: .reverse) private var items: [HistoryItem]
    @State private var search = ""
    @State private var confirmingClear = false

    private var shown: [HistoryItem] {
        search.trimmingCharacters(in: .whitespaces).isEmpty ? items : items.filter { $0.matches(search) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Caption("History")
                Spacer()
                Text("\(items.count)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Theme.secondary)
                TextField("Search questions", text: $search)
                    .textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.secondary)
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            if shown.isEmpty {
                Spacer()
                Text(items.isEmpty ? "Solved questions show up here." : "Nothing matches “\(search)”.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(shown) { item in
                            HistoryRow(item: item, selected: isSelected(item))
                                .onTapGesture { open(item) }
                                .contextMenu {
                                    Button("Delete", role: .destructive) { delete(item) }
                                }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
            }

            if !items.isEmpty {
                Divider().overlay(Theme.border)
                HStack {
                    Spacer()
                    Button("Clear History…") { confirmingClear = true }
                        .buttonStyle(.dmLink)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
        }
        .background(Theme.background)
        .alert("Clear the whole history?", isPresented: $confirmingClear) {
            Button("Clear History", role: .destructive) { clearAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All \(items.count) saved solutions are deleted from this Mac. This can't be undone.")
        }
    }

    private func isSelected(_ item: HistoryItem) -> Bool {
        (assistant.shownHistoryID ?? assistant.current?.historyID) == item.persistentModelID
    }

    private func open(_ item: HistoryItem) {
        withAnimation(.smooth(duration: 0.25)) {
            assistant.shownHistoryID = item.persistentModelID == assistant.current?.historyID ? nil : item.persistentModelID
        }
    }

    private func delete(_ item: HistoryItem) {
        if assistant.shownHistoryID == item.persistentModelID { assistant.shownHistoryID = nil }
        modelContext.delete(item)
        try? modelContext.save()
    }

    private func clearAll() {
        assistant.shownHistoryID = nil
        for item in items { modelContext.delete(item) }
        try? modelContext.save()
    }
}

private struct HistoryRow: View {
    let item: HistoryItem
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.questionText)
                .font(.system(size: 12.5))
                .lineLimit(2)
                .foregroundStyle(Theme.text)
            HStack(spacing: 6) {
                Text(item.finalAnswer)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(selected ? Theme.accent : Theme.text.opacity(0.85))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let feedback = item.feedback.flatMap(Feedback.init(rawValue:)) {
                    Image(systemName: feedback == .accepted ? "checkmark" : "xmark")
                        .foregroundStyle(feedback == .accepted ? Theme.green : Theme.red)
                        .help(feedback.label)
                }
                if item.verified {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(Theme.green)
                        .help("Verified")
                }
            }
            .font(.system(size: 10))
            HStack(spacing: 4) {
                Text(item.topic)
                Text("·")
                Text(item.date, format: .dateTime.month(.abbreviated).day().hour().minute())
            }
            .font(.system(size: 10.5))
            .foregroundStyle(Theme.secondary)
            .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Theme.accentSoft : (hovering ? Theme.card : .clear), in: RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.15), value: hovering)
    }
}
