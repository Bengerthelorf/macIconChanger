import Foundation

@main
enum AliasIdentityTests {
    static func main() throws {
        let first = AliasName(appName: "", aliasName: "")
        var second = AliasName(appName: "", aliasName: "")
        precondition(first.id != second.id, "new alias rows need distinct identities")
        let identity = second.id
        second.appName = "Renamed App"
        precondition(second.id == identity, "editing a name must preserve row selection identity")
        let folder = URL(fileURLWithPath: "/fixtures/Projects.v2")
        let app = URL(fileURLWithPath: "/fixtures/Editor.app")
        precondition(AliasName.key(for: folder) == "Projects.v2")
        precondition(AliasName.key(for: app) == "Editor")
        precondition(AliasName.getName(for: folder, aliases: ["Projects.v2": "folder", "Projects": "legacy"], removedAliases: []) == "folder")
        precondition(AliasName.getName(for: folder, aliases: ["Projects": "legacy"], removedAliases: []) == "legacy")
        precondition(AliasName.getName(for: app, aliases: ["Editor": "  Code \n"], removedAliases: []) == "Code")
        precondition(AliasName.getName(for: folder, aliases: ["Projects.v2": " ", "Projects": "legacy"], removedAliases: []) == nil)
        precondition(AliasName.getName(for: folder, aliases: ["Projects": "legacy"], removedAliases: ["Projects.v2"]) == nil)
        precondition(AliasName.getName(for: folder, aliases: ["Projects.v2": "folder"], removedAliases: ["Projects.v2"]) == "folder")

        let suite = "IconChanger.AliasTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = AliasName(appName: "System Settings", aliasName: "Settings")
        AliasNames.save([original], defaults: defaults)
        var edit = original
        edit.appName = "  Preferences "
        edit.aliasName = " System\n"
        let committed = try edit.validated(among: [original])
        precondition(committed.id == original.id && committed.appName == "Preferences" && committed.aliasName == "System")
        let duplicate = AliasName(appName: " System Settings ", aliasName: "New")
        do {
            _ = try duplicate.validated(among: [original])
            preconditionFailure("Whitespace cannot bypass duplicate validation")
        } catch AliasName.ValidationError.duplicate { }
        edit.aliasName = "  \n"
        do {
            _ = try edit.validated(among: [original])
            preconditionFailure("An incomplete draft must not erase a saved alias")
        } catch AliasName.ValidationError.incomplete { }
        precondition(AliasNames.getAll(defaults: defaults).first?.appName == original.appName)

        AliasNames.save([committed], removing: [original.appName], defaults: defaults)
        precondition(defaults.stringArray(forKey: "RemovedDefaultAliases") == [original.appName])
        AliasNames.save([original, AliasName(appName: "Preferences", aliasName: "Updated")], defaults: defaults)
        let updated = AliasNames.getAll(keepingIDsFrom: [committed], defaults: defaults)
        precondition(updated.first { $0.id == committed.id }?.aliasName == "Updated")
        precondition(defaults.stringArray(forKey: "RemovedDefaultAliases") == [])
        print("PASS: alias validation, stable selection and default alias removal on rename")
    }
}
