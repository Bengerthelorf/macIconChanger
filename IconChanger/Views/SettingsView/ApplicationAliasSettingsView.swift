//
//  ApplicationAliasSettingsView.swift
//  IconChanger
//

import SwiftUI

struct ApplicationAliasSettingsView: View {
    private struct Cell: Hashable {
        let id: UUID
        let field: WritableKeyPath<AliasName, String>
    }

    @State private var aliasNames = [AliasName]()
    @State private var selectedAlias = Set<AliasName.ID>()
    @State private var sortOrder = [KeyPathComparator(\AliasName.appName)]
    @State private var draft: AliasName?
    @State private var validationMessage: LocalizedStringKey?
    @State private var addingAlias = false
    @FocusState private var focusedCell: Cell?

    var body: some View {
        VStack {
            HStack {
                Text("Alias Names").font(.headline)
                Spacer()
                Button {
                    commitDraft()
                    addingAlias = true
                } label: {
                    Label("Add Alias", systemImage: "plus")
                }
                .help("Add Alias")

                Button(action: removeSelected) {
                    Label("Remove Alias", systemImage: "minus")
                }
                .help("Remove Alias")
                .disabled(selectedAlias.isEmpty)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)

            if let validationMessage {
                Label(validationMessage, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            Table(aliasNames, selection: $selectedAlias, sortOrder: $sortOrder) {
                TableColumn("App Name", value: \.appName) { row in
                    editor("App Name", row: row, field: \.appName)
                }
                TableColumn("Alias Name", value: \.aliasName) { row in
                    editor("Alias Name", row: row, field: \.aliasName)
                }
            }
            .onDeleteCommand(perform: focusedCell == nil ? removeSelected : nil)
            .onChange(of: focusedCell) { next in
                if draft?.id != next?.id { commitDraft() }
            }
            .onChange(of: sortOrder) { aliasNames.sort(using: $0) }
        }
        .onAppear(perform: reloadAliases)
        .onDisappear(perform: commitDraft)
        .onReceive(NotificationCenter.default.publisher(for: .aliasNamesDidChange)) { _ in
            reloadAliases()
        }
        .sheet(isPresented: $addingAlias) { SetAliasNameView() }
    }

    private func editor(
        _ title: LocalizedStringKey, row: AliasName, field: WritableKeyPath<AliasName, String>
    ) -> some View {
        let cell = Cell(id: row.id, field: field)
        return TextField(title, text: Binding(
            get: { draft?.id == row.id ? draft?[keyPath: field] ?? "" : row[keyPath: field] },
            set: { text in
                if draft?.id != row.id { draft = row }
                draft?[keyPath: field] = text
                validationMessage = nil
            }
        ))
        .focused($focusedCell, equals: cell)
        .onSubmit(commitDraft)
        .onExitCommand {
            draft = nil
            focusedCell = nil
        }
        .help(row[keyPath: field])
    }

    private func reloadAliases() {
        aliasNames = AliasNames.getAll(keepingIDsFrom: aliasNames).sorted(using: sortOrder)
        selectedAlias.formIntersection(aliasNames.map(\.id))
    }

    private func commitDraft() {
        guard let edit = draft else { return }
        draft = nil
        guard let index = aliasNames.firstIndex(where: { $0.id == edit.id }) else { return }
        do {
            let updated = try edit.validated(among: aliasNames)
            let old = aliasNames[index]
            guard old.appName != updated.appName || old.aliasName != updated.aliasName else { return }
            aliasNames[index] = updated
            AliasNames.save(aliasNames, removing: [old.appName])
        } catch AliasName.ValidationError.duplicate {
            validationMessage = "Each app name must be unique. Rename the duplicate before saving."
        } catch {
            validationMessage = "Enter both an app name and an alias."
        }
    }

    private func removeSelected() {
        let removed = aliasNames.filter { selectedAlias.contains($0.id) }
        guard !removed.isEmpty else { return }
        if let draft, selectedAlias.contains(draft.id) { self.draft = nil }
        aliasNames.removeAll { selectedAlias.contains($0.id) }
        selectedAlias.removeAll()
        validationMessage = nil
        AliasNames.save(aliasNames, removing: removed.map(\.appName))
    }
}
