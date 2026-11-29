import KingletKit
import SwiftUI
import UIKit

/// The list's own settings: categories among the wallets, their order, and which wallets the
/// list leaves out. The list itself has no edit mode and shows nothing about what is hidden.
struct OrganizeSheet: View {
    @Environment(WalletList.self) private var wallets
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            OrganizeTable(wallets: wallets)
                .ignoresSafeArea()
                .navigationTitle("Organize")
                .gradientTitle()
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

/// A UITableView, because SwiftUI's List moves rows only within one section, and here a
/// wallet is dragged from one category's card to another's.
private struct OrganizeTable: UIViewControllerRepresentable {
    let wallets: WalletList

    func makeUIViewController(context: Context) -> OrganizeTableController {
        OrganizeTableController(wallets: wallets)
    }

    func updateUIViewController(_ controller: OrganizeTableController, context: Context) {
        controller.refresh()
    }
}

/// One section per group of `WalletList.groups`: the wallets above any category first, with no
/// heading, then each category under its name. Categories move from the menu at their name.
final class OrganizeTableController: UITableViewController {
    private let wallets: WalletList
    private var groups: [WalletSection] = []

    init(wallets: WalletList) {
        self.wallets = wallets
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.isEditing = true
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "wallet")
        tableView.sectionHeaderTopPadding = 8
        tableView.tableHeaderView = hosted {
            Text("Hidden wallets are not shown or counted in the total.")
                .font(.subheadline)
                .foregroundStyle(.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        tableView.tableFooterView = hosted {
            Button("New category", systemImage: "plus") { [weak self] in _ = self?.wallets.addCategory() }
                .secondaryButton()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
        }
        refresh()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // A table header or footer view keeps the height it is given, so fit it to its text.
        for (view, assign) in [(tableView.tableHeaderView, { self.tableView.tableHeaderView = $0 }),
                               (tableView.tableFooterView, { self.tableView.tableFooterView = $0 })] {
            guard let view else { continue }
            let height = view.systemLayoutSizeFitting(
                CGSize(width: tableView.bounds.width, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
            if view.frame.height != height {
                view.frame.size.height = height
                assign(view)
            }
        }
    }

    /// Takes the list as it is now. A renamed wallet or category alone does not reload: its
    /// field already shows the name.
    func refresh() {
        let new = wallets.groups
        guard new != groups else { return }
        let renamedOnly = new.map(Self.shape) == groups.map(Self.shape)
        groups = new
        if !renamedOnly && isViewLoaded { tableView.reloadData() }
    }

    private static func shape(_ group: WalletSection) -> [String] {
        [group.category?.id ?? ""] + group.entries.map { "\($0.id) \($0.hidden)" }
    }

    private func hosted<Content: View>(@ViewBuilder _ content: () -> Content) -> UIView {
        let view = UIHostingConfiguration(content: content)
            .margins(.horizontal, 20)
            .margins(.vertical, 12)
            .makeContentView()
        view.frame.size = CGSize(width: tableView.bounds.width, height: 44)
        return view
    }

    // MARK: Data source

    override func numberOfSections(in tableView: UITableView) -> Int { groups.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        groups[section].entries.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "wallet", for: indexPath)
        let entry = groups[indexPath.section].entries[indexPath.row]
        let wallets = wallets
        cell.contentConfiguration = UIHostingConfiguration {
            // By id, so a reused cell does not keep another wallet's name being typed.
            WalletOrganizeRow(entry: entry, wallets: wallets).id(entry.id)
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard let category = groups[section].category else { return nil }
        let wallets = wallets
        return UIHostingConfiguration {
            CategoryHeader(category: category, wallets: wallets,
                           canMoveUp: section > 1, canMoveDown: section < groups.count - 1)
                .id(category.id)
        }
        // The menu's centre over the rows' reorder handles: the header is as wide as the card,
        // and the handle's centre is 31 points in from its edge (iPhone 15, iOS 26.5).
        .margins(.leading, 20)
        .margins(.trailing, 9)
        .margins(.vertical, 4)
        .makeContentView()
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        let group = groups[section]
        return group.category != nil && group.entries.isEmpty ? String(localized: "Drag a wallet here.") : nil
    }

    // MARK: Moving

    override func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle {
        .none
    }

    override func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool {
        false
    }

    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool { true }

    override func tableView(_ tableView: UITableView, moveRowAt source: IndexPath, to destination: IndexPath) {
        let entry = groups[source.section].entries[source.row]
        wallets.moveWallet(entry.id, toGroup: destination.section, at: destination.row)
        // The table has moved the row itself; take the list without reloading it.
        groups = wallets.groups
        guard source.section != destination.section else { return }
        // Then the two sections, whose footers and top gaps depend on whether they are empty.
        // Not before the dropped row has landed: a reload during the drop left it half drawn
        // under the others (iPhone, 24 November 2026).
        let sections = IndexSet([source.section, destination.section])
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, self.tableView.numberOfSections == self.groups.count else { return }
            UIView.performWithoutAnimation { self.tableView.reloadSections(sections, with: .none) }
        }
    }

    // MARK: Gaps

    /// The group above any category has no heading, and no gap at all while it is empty.
    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        section == 0 && groups[0].entries.isEmpty ? .leastNonzeroMagnitude : UITableView.automaticDimension
    }

    override func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        section == 0 && groups[0].entries.isEmpty ? .leastNonzeroMagnitude : UITableView.automaticDimension
    }
}

/// A category's name, edited in place, and the menu that moves or deletes it.
private struct CategoryHeader: View {
    let category: WalletCategory
    let wallets: WalletList
    let canMoveUp: Bool
    let canMoveDown: Bool

    var body: some View {
        HStack {
            NameField(name: category.name, prompt: "Category name") { wallets.renameCategory(category.id, to: $0) }
                .font(.title3.bold())
            Menu {
                if canMoveUp {
                    Button("Move up", systemImage: "arrow.up") { wallets.moveCategory(category.id, by: -1) }
                }
                if canMoveDown {
                    Button("Move down", systemImage: "arrow.down") { wallets.moveCategory(category.id, by: 1) }
                }
                Button("Delete category", systemImage: "trash", role: .destructive) {
                    wallets.removeCategory(category.id)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("Category actions")
        }
    }
}

private struct WalletOrganizeRow: View {
    let entry: WalletEntry
    let wallets: WalletList

    var body: some View {
        HStack(spacing: 12) {
            Button {
                wallets.setHidden(entry.id, !entry.hidden)
            } label: {
                Image(systemName: entry.hidden ? "eye.slash" : "eye")
                    .frame(width: 28)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(entry.hidden ? "Show \(entry.name)" : "Hide \(entry.name)")
            NameField(name: entry.name, prompt: "Wallet name") { wallets.rename(entry.id, to: $0) }
                .foregroundStyle(entry.hidden ? Color.secondaryText : Color.primary)
        }
    }
}

/// A name that is renamed by tapping it. Saved when the field is left or Done is tapped, not
/// at every letter: an emptied field then brings back the name it had, not its first letter.
private struct NameField: View {
    let name: String
    let prompt: LocalizedStringKey
    let rename: (String) -> Void
    @State private var text = ""
    @State private var saved = ""
    @FocusState private var editing: Bool

    var body: some View {
        TextField(prompt, text: $text)
            .submitLabel(.done)
            .focused($editing)
            .onAppear {
                text = name
                saved = name
            }
            .onChange(of: editing) { if !editing { save() } }
            .onDisappear(perform: save)
    }

    private func save() {
        guard text != saved else { return }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = saved
        } else {
            rename(text)
            saved = text
        }
    }
}

#if DEBUG
#Preview("Organize") {
    Text("List")
        .sheet(isPresented: .constant(true)) { OrganizeSheet() }
        .previewing([("Savings", .funded), ("Mining", .syncing), ("Spending", .pendingSend)])
}
#endif
