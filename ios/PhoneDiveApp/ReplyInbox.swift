import Foundation
import SwiftUI
import UIKit

/// One persisted AI answer in the local Reply Inbox (latest 30 replies, backup-excluded).
struct SavedReplyItem: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let date: Date
    let prompt: String?
    let text: String

    init(id: UUID = UUID(), date: Date = Date(), prompt: String? = nil, text: String) {
        self.id = id
        self.date = date
        self.prompt = prompt
        self.text = text
    }
}

/// Stores the latest 30 answers in a file-protected, backup-excluded file on this iPhone.
@MainActor
@Observable
final class ReplyInboxStore {
    static let shared = ReplyInboxStore()
    static let maxEntries = 30

    private(set) var items: [SavedReplyItem] = []

    private let fileURL: URL = {
        let base = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? URL.temporaryDirectory
        return base.appendingPathComponent("Replies/history.json")
    }()

    private init() {
        load()
    }

    func record(text: String, prompt: String? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let first = items.first, first.text == trimmed, Date().timeIntervalSince(first.date) < 3 {
            return
        }
        items.insert(SavedReplyItem(prompt: prompt?.trimmingCharacters(in: .whitespacesAndNewlines), text: trimmed), at: 0)
        if items.count > Self.maxEntries {
            items = Array(items.prefix(Self.maxEntries))
        }
        save()
    }

    func remove(at offsets: IndexSet) {
        items.remove(atOffsets: offsets)
        save()
    }

    func clear() {
        items = []
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([SavedReplyItem].self, from: data) else {
            return
        }
        items = Array(decoded.prefix(Self.maxEntries))
    }

    private func save() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = fileURL
        try? url.setResourceValues(values)
    }
}

struct ReplyInboxSheet: View {
    @Bindable var agent: PhoneDiveAgent
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false
    @State private var copiedID: UUID?

    private var store: ReplyInboxStore { ReplyInboxStore.shared }
    private func t(_ key: String) -> String { agent.loc(key) }

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.items) { item in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(item.date, format: .dateTime.month().day().hour().minute())
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                // Local-only copy avoids leaking answers over Universal Clipboard.
                                UIPasteboard.general.setItems(
                                    [["public.utf8-plain-text": item.text]],
                                    options: [.localOnly: true]
                                )
                                copiedID = item.id
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } label: {
                                Label(
                                    copiedID == item.id ? t("inbox.copied") : t("common.copy"),
                                    systemImage: copiedID == item.id ? "checkmark" : "doc.on.doc"
                                )
                                .font(.caption2.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)

                            ShareLink(item: item.text) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.caption2.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }

                        if let prompt = item.prompt, !prompt.isEmpty {
                            Text(prompt)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }

                        Text(item.text)
                            .font(.subheadline)
                            .textSelection(.enabled)
                            .privacySensitive()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)
                }
                .onDelete(perform: store.remove)

                if !store.items.isEmpty {
                    Section {} footer: {
                        Text(t("inbox.footer"))
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background { DiveSky(calm: true) }
            .foregroundStyle(DivePalette.ink)
            .overlay {
                if store.items.isEmpty {
                    ContentUnavailableView(
                        t("inbox.empty_title"),
                        systemImage: "bubble.left.and.text.bubble.right",
                        description: Text(t("inbox.empty_desc"))
                    )
                }
            }
            .navigationTitle(t("inbox.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !store.items.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(t("inbox.clear_all"), systemImage: "trash", role: .destructive) {
                            confirmClear = true
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(t("common.done")) { dismiss() }
                }
            }
            .confirmationDialog(t("inbox.clear_confirm"), isPresented: $confirmClear, titleVisibility: .visible) {
                Button(t("inbox.clear_all"), role: .destructive) { store.clear() }
            }
            .preferredColorScheme(.light)
            .tint(DivePalette.skyBlue)
        }
    }
}
