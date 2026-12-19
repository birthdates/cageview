import Foundation

public final class ConfigStore {
    public let baseDirectory: URL
    private let fm = FileManager.default
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(baseDirectory: URL? = nil) {
        if let dir = baseDirectory {
            self.baseDirectory = dir
        } else {
            let home = fm.homeDirectoryForCurrentUser
            self.baseDirectory = home.appendingPathComponent(".config/cageview", isDirectory: true)
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    private var configURL: URL { baseDirectory.appendingPathComponent("config.json") }
    private var historyURL: URL { baseDirectory.appendingPathComponent("history.json") }
    public var profilesDirectory: URL { baseDirectory.appendingPathComponent("profiles", isDirectory: true) }
    public var themesDirectory: URL { baseDirectory.appendingPathComponent("themes", isDirectory: true) }

    public func ensureDirectories() throws {
        try fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: profilesDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: themesDirectory, withIntermediateDirectories: true)
    }

    public func loadConfig() -> AppConfig {
        guard let data = try? Data(contentsOf: configURL),
              let cfg = try? decoder.decode(AppConfig.self, from: data) else {
            return AppConfig()
        }
        return cfg
    }

    public func saveConfig(_ config: AppConfig) throws {
        try ensureDirectories()
        let data = try encoder.encode(config)
        try data.write(to: configURL, options: .atomic)
    }

    public func loadHistory() -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: historyURL),
              let entries = try? decoder.decode([HistoryEntry].self, from: data) else {
            return []
        }
        return entries
    }

    public func appendHistory(_ entry: HistoryEntry, maxEntries: Int = 50) throws {
        var entries = loadHistory()
        entries.insert(entry, at: 0)
        if entries.count > maxEntries {
            entries = Array(entries.prefix(maxEntries))
        }
        try ensureDirectories()
        let data = try encoder.encode(entries)
        try data.write(to: historyURL, options: .atomic)
    }

    public func loadCustomProfiles() -> [SandboxProfile] {
        guard let files = try? fm.contentsOfDirectory(at: profilesDirectory, includingPropertiesForKeys: nil) else {
            return []
        }
        return files.filter { $0.pathExtension == "json" }.compactMap { url in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? decoder.decode(SandboxProfile.self, from: data)
        }
    }

    public func saveProfile(_ profile: SandboxProfile) throws {
        try profile.validate()
        try ensureDirectories()
        let safeName = profile.name.replacingOccurrences(of: "/", with: "-")
        let url = profilesDirectory.appendingPathComponent("\(safeName).json")
        let data = try encoder.encode(profile)
        try data.write(to: url, options: .atomic)
    }

    public func loadThemes() -> [AppTheme] {
        var themes = AppTheme.builtIns
        guard let files = try? fm.contentsOfDirectory(at: themesDirectory, includingPropertiesForKeys: nil) else {
            return themes
        }
        for url in files where url.pathExtension == "json" {
            if let data = try? Data(contentsOf: url),
               let theme = try? decoder.decode(AppTheme.self, from: data) {
                if !themes.contains(where: { $0.name == theme.name }) {
                    themes.append(theme)
                }
            }
        }
        return themes
    }

    public func exportJSON<T: Encodable>(_ value: T, to path: String) throws {
        let data = try encoder.encode(value)
        let url = URL(fileURLWithPath: path)
        try data.write(to: url, options: .atomic)
    }
}
