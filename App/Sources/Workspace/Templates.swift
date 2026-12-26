import Foundation

/// What a project can become on GitHub's machines. The starting points are in Resources/Templates;
/// .github/workflows/templates.yml builds each of them for real.
enum AppKind: String, CaseIterable, Identifiable {
    case ios, android, windows
    var id: String { rawValue }
    var title: String { switch self { case .ios: "iPhone-App"; case .android: "Android-App"; case .windows: "Windows-Programm" } }
    var result: String { switch self { case .ios: "IPA"; case .android: "APK"; case .windows: "EXE" } }
    var detail: String {
        switch self {
        case .ios: "Swift und SwiftUI. Ergibt eine unsignierte IPA."
        case .android: "Kotlin und Compose. Ergibt eine APK mit Testsignatur."
        case .windows: "C# und WPF. Ergibt eine einzelne EXE."
        }
    }
    var symbol: String { switch self { case .ios: "iphone"; case .android: "candybarphone"; case .windows: "desktopcomputer" } }
}

enum Templates {
    /// The name as it may stand in source code of every template: letters, digits and harmless signs.
    static func display(_ name: String) -> String {
        let kept = String(name.filter { $0.isLetter || $0.isNumber || " -_.!+,".contains($0) }).trimmingCharacters(in: .whitespaces)
        return kept.isEmpty ? "App" : kept
    }

    /// A name for files, targets and bundle ids: "Meine Über-App" becomes "MeineUeberApp".
    static func identifier(_ name: String) -> String {
        var text = name.precomposedStringWithCanonicalMapping
        for (from, to) in ["ä": "ae", "ö": "oe", "ü": "ue", "Ä": "Ae", "Ö": "Oe", "Ü": "Ue", "ß": "ss"] { text = text.replacingOccurrences(of: from, with: to) }
        text = text.folding(options: .diacriticInsensitive, locale: nil)
        let words = text.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        var out = words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        if out.first?.isLetter != true { out = "App" + out }
        // Names that would hide a module the templates import.
        if ["App", "MainApp", "Swift", "SwiftUI", "UIKit", "Foundation", "Combine"].contains(out) { out += "1" }
        return String(out.prefix(40))
    }

    /// Whether nothing is there yet that a template could get in the way of.
    static func fits(_ folder: URL) -> Bool {
        let there = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return there.allSatisfy { $0.hasPrefix(".") && $0 != ".github" || ["AGENTS.md", "README.md", "LICENSE", "Ergebnisse"].contains($0) }
    }

    /// Writes the template. Files that exist stay as they are.
    static func write(_ kind: AppKind, to folder: URL, from source: URL) throws {
        let name = display(folder.lastPathComponent), id = identifier(folder.lastPathComponent)
        let files = FileManager.default
        let base = source.appendingPathComponent(kind.rawValue, isDirectory: true)
        guard let all = files.subpaths(atPath: base.path), !all.isEmpty else { throw CocoaError(.fileNoSuchFile) }
        for path in all.sorted() {
            var folderFlag: ObjCBool = false
            let from = base.appendingPathComponent(path)
            guard files.fileExists(atPath: from.path, isDirectory: &folderFlag), !folderFlag.boolValue else { continue }
            let to = folder.appendingPathComponent(["build.yml": ".github/workflows/build.yml", "gitignore": ".gitignore"][path] ?? path.replacingOccurrences(of: "__ID__", with: id))
            guard !files.fileExists(atPath: to.path) else { continue }
            let text = try String(contentsOf: from, encoding: .utf8).replacingOccurrences(of: "__NAME__", with: name)
                .replacingOccurrences(of: "__ID__", with: id).replacingOccurrences(of: "__LOWER__", with: id.lowercased())
            try files.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: to, atomically: true, encoding: .utf8)
        }
    }

    /// The workflows of a project that can be started by hand and give a file back, "build.yml" first.
    static func workflows(_ folder: URL) -> [String] {
        let place = folder.appendingPathComponent(".github/workflows")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: place.path)) ?? []).filter { $0.hasSuffix(".yml") || $0.hasSuffix(".yaml") }
        return names.filter {
            let text = (try? String(contentsOf: place.appendingPathComponent($0), encoding: .utf8)) ?? ""
            return text.contains("workflow_dispatch") && text.contains("upload-artifact")
        }.sorted { ($0 == "build.yml" ? 0 : 1, $0) < ($1 == "build.yml" ? 0 : 1, $1) }
    }

    static func setUp(_ kind: AppKind) -> String {
        """
        Richte dieses Projekt so ein, dass GitHub Actions daraus eine \(kind.result) baut (\(kind.title)). Sieh dir zuerst an, was schon da ist, und behalte Sprache und Technik bei, wenn sie dafür taugen. Lege `.github/workflows/build.yml` an: Start nur über `workflow_dispatch`, passender GitHub-Runner, \(kind == .ios ? "unsigniert (CODE_SIGNING_ALLOWED=NO, Payload-Ordner als .ipa gepackt)" : kind == .android ? "installierbare Debug-APK, deren Schlüssel über actions/cache gleich bleibt" : "eine einzelne EXE für win-x64, die ohne weitere Installation läuft"), und die fertige Datei am Ende mit `actions/upload-artifact`. Hier auf dem iPhone lässt sich das nicht übersetzen, prüfe den Code deshalb besonders sorgfältig. Sag mir danach kurz, was du geändert hast.
        """
    }
}
