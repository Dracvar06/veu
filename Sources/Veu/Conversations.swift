import Foundation
import SwiftUI

/// One question and its answer in Ask Veu.
struct AskTurn: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var question: String
    /// The text that was selected, if you asked about it.
    var selection: String?
    var answer: String
    /// True if it was answered online (so the question left the Mac).
    var online = false
    /// True if the answer is a new version of the selected text.
    var change: Bool?
    /// True if a picture of the screen was sent with it (the picture itself isn't kept).
    var sawScreen: Bool?
    /// The name of your own assistant, if it was asked for this.
    var assistant: String?
    /// What the assistant asked your yes for, and what you answered.
    var approvals: [Approval]?
    /// GLM was chosen but didn't answer, so a model on this Mac did: said on the answer.
    var warning: String?
    /// The answer asks a yes/no question: the card shows Yes and No buttons (only on the last answer).
    var yesNo: Bool?
}

/// A question and its follow-ups.
struct Conversation: Codable, Identifiable, Equatable {
    var id = UUID()
    var turns: [AskTurn] = []

    var title: String { turns.first?.question ?? "" }
    var updated: Date { turns.last?.date ?? .distantPast }

    var plainText: String {
        turns.map { t in
            "\(L("You")): \(t.question)\n" + (t.selection.map { "[\($0)]\n" } ?? "") + "\nVeu: \(t.answer)"
        }.joined(separator: "\n\n")
    }

    func contains(_ search: String) -> Bool {
        search.isEmpty || turns.contains {
            $0.question.localizedStandardContains(search) || $0.answer.localizedStandardContains(search)
                || $0.selection?.localizedStandardContains(search) == true
        }
    }
}

/// Past conversations, newest first, in one file on this Mac that only you can read.
final class ConversationStore: ObservableObject {
    static let shared = ConversationStore(file: Settings.supportDir.appendingPathComponent("conversations.json"))
    static let limit = 200

    @Published private(set) var all: [Conversation] = []
    private let file: URL?

    /// `file` nil: nothing is read or saved (tests).
    init(file: URL?, sample: [Conversation] = []) {
        self.file = file
        all = sample
        guard let file, let data = try? Data(contentsOf: file) else { return }
        if let saved = try? JSONDecoder().decode([Conversation].self, from: data) {
            all = saved
        } else {  // unreadable: set it aside instead of overwriting it
            try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970))"))
        }
    }

    func save(_ conversation: Conversation) {
        all.removeAll { $0.id == conversation.id }
        all.insert(conversation, at: 0)
        if all.count > Self.limit { all.removeLast(all.count - Self.limit) }
        write()
    }

    func delete(_ id: UUID) {
        all.removeAll { $0.id == id }
        write()
    }

    func deleteAll() {
        all = []
        write()
    }

    private func write() {
        guard let file else { return }
        if all.isEmpty { try? FileManager.default.removeItem(at: file); return }
        guard let data = try? JSONEncoder().encode(all) else { return }
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

// MARK: - Settings › Conversations

struct ConversationsPane: View {
    @ObservedObject var prefs: Prefs
    @ObservedObject var store: ConversationStore
    @State private var search = ""
    @State var open: UUID?
    @State private var confirmDeleteAll = false

    private var found: [Conversation] { store.all.filter { $0.contains(search) } }

    var body: some View {
        PaneHeader(title: L("Conversations"), subtitle: L("What you asked Veu, with the answers."))
        Card {
            Toggle("Keep past conversations", isOn: $prefs.keepConversations)
            Hint(text: Lf("The last %lld are kept, only on this Mac. Turning this off stops saving new ones; the ones below stay until you delete them.", ConversationStore.limit))
            if !store.all.isEmpty {
                HStack {
                    TextField(L("Search"), text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 280)
                    Spacer()
                    Button("Delete all…", role: .destructive) { confirmDeleteAll = true }
                }
            }
        }
        .confirmationDialog(L("Delete all conversations?"), isPresented: $confirmDeleteAll) {
            Button("Delete all", role: .destructive) { store.deleteAll() }
        } message: { Text("This can't be undone.") }
        if store.all.isEmpty {
            Hint(text: Lf("Nothing here yet. Hold %@ and ask something.", prefs.shortcuts[.ask]?.title ?? ""))
        } else if found.isEmpty {
            Hint(text: L("Nothing found."))
        }
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(found) { row($0) }
        }
    }

    private func row(_ c: Conversation) -> some View {
        Card {
            Button { withAnimation(.easeOut(duration: 0.15)) { open = open == c.id ? nil : c.id } } label: {
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: open == c.id ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 12)
                    Text(c.title).fontWeight(.medium).lineLimit(open == c.id ? nil : 1).multilineTextAlignment(.leading)
                    Spacer()
                    if c.turns.count > 1 { Text("\(c.turns.count)").font(.callout).foregroundStyle(.secondary) }
                    Text(c.updated.formatted(date: .abbreviated, time: .shortened)).font(.callout).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open == c.id {
                ForEach(c.turns) { turn($0) }
                HStack {
                    Button("Continue") { AskVeu.onContinue(c) }
                    Button("Copy") { Paster.copy(c.plainText) }
                    Spacer()
                    Button("Delete", role: .destructive) { store.delete(c.id) }
                }
            }
        }
    }

    private func turn(_ t: AskTurn) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(t.question)
                if let s = t.selection { Text(s).font(.callout).foregroundStyle(.secondary).lineLimit(4) }
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.08)))
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 60)
            Text(t.answer).frame(maxWidth: .infinity, alignment: .leading)
            Text(AskVeu.source(t)).font(.caption).foregroundStyle(.secondary)
        }
        .textSelection(.enabled)
    }
}
