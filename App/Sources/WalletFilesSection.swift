import CoreTransferable
import KingletKit
import SwiftUI
import UniformTypeIdentifiers

/// A file for the share sheet, written when the user picks where it goes (db-52).
private struct ExportFile: Transferable {
    let name: String
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { file in
            let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: file.name)
            try Data(file.text.utf8).write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

/// The wallet's history and notes as files, and notes back in. Without something to export
/// the button stays active and says why.
struct WalletFilesSection: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(WalletList.self) private var wallets
    @State private var importing = false
    @State private var message: LocalizedStringResource?

    var body: some View {
        Section {
            if let history = wallet.snapshot?.history, !history.isEmpty {
                let text = HistoryFile.text(history, notes: wallet.notes)
                share("Export transactions", ExportFile(name: "\(fileName) transactions.csv", text: text)) // verbatim
            } else {
                Button("Export transactions", systemImage: "square.and.arrow.up") {
                    if wallet.snapshot?.syncedHeight == nil {
                        message = "Pull to refresh on the wallet screen, then tap Export transactions."
                    } else {
                        message = "This wallet has no transactions yet."
                    }
                }
            }
            if wallet.notes.isEmpty {
                Button("Export notes", systemImage: "square.and.arrow.up") { message = "This wallet has no notes yet." }
            } else {
                share("Export notes", ExportFile(name: "\(fileName) notes.jsonl", text: NoteFile.text(wallet.notes))) // verbatim
            }
            Button("Import notes", systemImage: "square.and.arrow.down") { importing = true }
        } footer: {
            Text("Exported files are plain text. Anyone who gets them can read your history and notes.")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .plainText, .data]) { picked in
            guard case .success(let url) = picked else { return }
            importNotes(from: url)
        }
        .alert(message ?? "", isPresented: Binding { message != nil } set: { if !$0 { message = nil } }) {
            Button("OK") {}
        }
    }

    private func share(_ title: LocalizedStringResource, _ file: ExportFile) -> some View {
        ShareLink(item: file, preview: SharePreview(file.name)) { Label(String(localized: title), systemImage: "square.and.arrow.up") }
    }

    /// The wallet's name without what a file name cannot hold.
    private var fileName: String {
        let name = wallets.entry(of: wallet)?.name ?? "Kinglet" // verbatim
        return String(name.map { "/:\\".contains($0) ? "-" : $0 })
    }

    private func importNotes(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // One byte over the limit is enough for the kit to refuse the file.
        let handle = try? FileHandle(forReadingFrom: url)
        defer { try? handle?.close() }
        let data = (try? handle?.read(upToCount: NoteFile.maximumSize + 1)) ?? Data()
        switch wallet.importNotes(data) {
        case .added(0): message = "No notes added. The file has no new notes for this wallet."
        case .added(let count): message = "\(count) notes added"
        case .notANotesFile: message = "This file has no notes Kinglet can read."
        case .notSynced: message = "Pull to refresh on the wallet screen, then tap Import notes."
        }
    }
}

#if DEBUG
#Preview("Wallet files") { NavigationStack { List { WalletFilesSection() } }.previewing(.funded) }
#endif
