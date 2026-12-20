//
//  SetAliasNameView.swift
//  IconChanger
//

import SwiftUI

struct SetAliasNameView: View {
    private let raw: String?
    private let lastText: String
    @State private var entry: AliasName
    @State private var duplicate = false
    @FocusState private var focusedField: Field?
    @Environment(\.dismiss) private var dismiss

    private enum Field { case app, alias }

    init(raw: String? = nil, lastText: String = "") {
        self.raw = raw
        self.lastText = lastText
        _entry = State(initialValue: AliasName(appName: raw ?? "", aliasName: lastText))
    }

    private var canSave: Bool {
        !duplicate
            && !entry.appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !entry.aliasName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(raw == nil ? "Add Alias" : "Set Alias Name").font(.headline)
            Form {
                if let raw {
                    LabeledContent("App Name") {
                        Text(raw).lineLimit(1).truncationMode(.middle).help(raw)
                    }
                } else {
                    TextField("App Name", text: $entry.appName)
                        .focused($focusedField, equals: .app)
                        .onChange(of: entry.appName) { _ in duplicate = false }
                        .onSubmit { focusedField = .alias }
                }
                TextField("Alias Name", text: $entry.aliasName)
                    .focused($focusedField, equals: .alias)
                    .onSubmit(save)
            }
            if duplicate {
                Label("Each app name must be unique. Rename the duplicate before saving.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if let raw, !lastText.isEmpty {
                    Button("Remove Alias", role: .destructive) {
                        AliasName.setEmpty(for: raw)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { focusedField = raw == nil ? .app : .alias }
    }

    private func save() {
        guard canSave else { return }
        if let raw {
            let alias = entry.aliasName.trimmingCharacters(in: .whitespacesAndNewlines)
            if alias != lastText { AliasName.setName(alias, for: raw) }
        } else {
            let rows = AliasNames.getAll()
            guard let newAlias = try? entry.validated(among: rows) else {
                duplicate = true
                focusedField = .app
                return
            }
            AliasNames.save(rows + [newAlias])
        }
        dismiss()
    }
}

func setupDefaultAliasNames() {
    let defaultAlias = [
        "wechatwebdevtools": "wechat dev",
        "WebStorm Early Access Program": "WebStorm",
        "PyCharm Professional Edition": "PyCharm",
        "语雀": "yuque",
        "System Settings": "Settings",
        "Readwise_iBooks": "Readwise",
        "Adobe Photoshop (Beta)": "Photoshop",
        "Adobe Bridge (Beta)": "Bridge",
        "Adobe Illustrator (Beta)": "Illustrator",
        "Adobe Illustrator 2023": "Illustrator",
        "PyCharm Community": "PyCharm",
    ]

    let removedDefaults = UserDefaults.standard.stringArray(forKey: "RemovedDefaultAliases") ?? []

    if let data = UserDefaults.standard.data(forKey: "AliasName"),
       var storedAlias = try? JSONDecoder().decode([String: String].self, from: data) {

        for (key, value) in defaultAlias {
            if storedAlias[key] == nil && !removedDefaults.contains(key) {
                storedAlias[key] = value
            }
        }
        UserDefaults.standard.set(try? JSONEncoder().encode(storedAlias), forKey: "AliasName")
    } else {
        let filtered = defaultAlias.filter { !removedDefaults.contains($0.key) }
        UserDefaults.standard.set(try? JSONEncoder().encode(filtered), forKey: "AliasName")
    }
}
