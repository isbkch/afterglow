import AppKit

/// Resolves app names and icons through Launch Services and caches them.
@MainActor
final class AppIdentity {
    static let shared = AppIdentity()

    private var names: [String: String] = [:]
    private var icons: [String: NSImage] = [:]
    private var urls: [String: URL?] = [:]

    func name(for bundleID: String) -> String {
        if let cached = names[bundleID] { return cached }
        var resolved: String?
        if let url = applicationURL(for: bundleID) {
            let bundle = Bundle(url: url)
            resolved = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
                ?? FileManager.default.displayName(atPath: url.path)
        }
        let trimmed = resolved?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (trimmed?.isEmpty == false ? trimmed! : Self.fallbackName(for: bundleID))
        names[bundleID] = name
        return name
    }

    func icon(for bundleID: String) -> NSImage {
        if let cached = icons[bundleID] { return cached }
        let image: NSImage
        if let url = applicationURL(for: bundleID) {
            image = NSWorkspace.shared.icon(forFile: url.path)
        } else if let symbol = NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil) {
            image = symbol
        } else {
            image = NSWorkspace.shared.icon(forFile: "/Applications")
        }
        image.size = NSSize(width: 64, height: 64)
        icons[bundleID] = image
        return image
    }

    private func applicationURL(for bundleID: String) -> URL? {
        if let cached = urls[bundleID] { return cached }
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        urls[bundleID] = url
        return url
    }

    static func fallbackName(for bundleID: String) -> String {
        // "com.figma.Desktop" is Figma: the last part is often a platform or a role, not the name.
        let generic: Set<String> = ["desktop", "app", "client", "mac", "macos", "osx", "electron", "helper"]
        let parts = bundleID.split(separator: ".").map(String.init)
        let last = parts.dropFirst().last { !generic.contains($0.lowercased()) } ?? parts.last ?? bundleID
        var words: [String] = []
        var current = ""
        for character in last {
            if character == "-" || character == "_" || character == " " {
                if !current.isEmpty { words.append(current); current = "" }
            } else if character.isUppercase, !current.isEmpty, !current.allSatisfy(\.isUppercase) {
                words.append(current)
                current = String(character)
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { words.append(current) }
        let name = words.map { word -> String in
            guard let first = word.first else { return word }
            return String(first).uppercased() + word.dropFirst()
        }.joined(separator: " ")
        return name.isEmpty ? bundleID : name
    }
}
