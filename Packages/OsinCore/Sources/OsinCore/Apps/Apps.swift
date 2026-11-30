import CoreServices
import Foundation

/// An app the user can uninstall: in `/Applications` or `~/Applications` (or a folder inside them),
/// not Apple's own and not Osin.
public struct InstalledApp: Sendable, Identifiable, Equatable {
    public enum Source: Sendable, Equatable {
        case appStore
        /// Installed with `brew install --cask`; the token uninstalls it with Homebrew.
        case homebrew(cask: String)
        case other
    }

    public var id: String {
        url.path
    }

    public let url: URL
    public let name: String
    public let bundleID: String
    public let version: String?
    public let bytes: UInt64
    /// When the app was last opened, from Spotlight (nil when Spotlight does not know).
    public let lastUsed: Date?
    public let source: Source
    /// What the bundle was when listed; uninstalling refuses anything else.
    public let identity: FileIdentity?

    public init(
        url: URL, name: String, bundleID: String, version: String?, bytes: UInt64, lastUsed: Date?, source: Source,
        identity: FileIdentity?
    ) {
        self.url = url
        self.name = name
        self.bundleID = bundleID
        self.version = version
        self.bytes = bytes
        self.lastUsed = lastUsed
        self.source = source
        self.identity = identity
    }
}

/// Where uninstallable apps live and which bundles may be uninstalled.
public enum AppFolders {
    public static let osinBundleID = "com.vigentix.osin"

    public static func roots(home: URL, system: URL = URL(fileURLWithPath: "/")) -> [URL] {
        [system.appendingPathComponent("Applications"), home.appendingPathComponent("Applications")]
    }

    /// An `.app` folder directly in an app folder or one level down (`/Applications/Adobe X/X.app`),
    /// reached without links, that is not Apple's or Osin.
    /// A bundle ID that is safe to put in a file name: letters, digits, `-`, `_` and single dots, no
    /// path separators or `..` (an app could otherwise point its "leftovers" at another app's data).
    public static func isValidBundleID(_ id: String) -> Bool {
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && id.count <= 255 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        }
    }

    public static func isUninstallable(_ url: URL, bundleID: String?, home: URL, system: URL = URL(fileURLWithPath: "/")) -> Bool {
        let path = url.standardizedFileURL.path
        guard url.pathExtension == "app", url.resolvingSymlinksInPath().standardizedFileURL.path == path, let bundleID,
              isValidBundleID(bundleID), !bundleID.lowercased().hasPrefix("com.apple."), bundleID.lowercased() != osinBundleID
        else { return false }
        return roots(home: home, system: system).contains { root in
            let rootPath = root.standardizedFileURL.path
            guard path.hasPrefix(rootPath + "/") else { return false }
            let depth = path.dropFirst(rootPath.count + 1).split(separator: "/").count
            return depth == 1 || depth == 2
        }
    }
}

/// Lists the apps the user can uninstall.
public enum AppInventory {
    /// Every uninstallable app, largest first. Measuring takes a few seconds for a full Applications folder.
    public static func scan(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        system: URL = URL(fileURLWithPath: "/"),
        casks: [String: String]? = nil
    ) -> [InstalledApp] {
        let casks = casks ?? homebrewCasks(home: home)
        var apps: [InstalledApp] = []
        for root in AppFolders.roots(home: home, system: system) {
            for url in bundles(in: root) {
                if let app = read(url, home: home, system: system, casks: casks) {
                    apps.append(app)
                }
            }
        }
        return apps.sorted { $0.bytes > $1.bytes }
    }

    /// `.app` folders directly in `root` and one level down, without following links.
    static func bundles(in root: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey]
        let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: keys)) ?? []
        var result: [URL] = []
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: Set(keys))
            guard values?.isSymbolicLink != true, values?.isDirectory == true else { continue }
            if entry.pathExtension == "app" {
                result.append(entry)
            } else {
                let inner = (try? FileManager.default.contentsOfDirectory(at: entry, includingPropertiesForKeys: keys)) ?? []
                result += inner.filter { url in
                    let values = try? url.resourceValues(forKeys: Set(keys))
                    return url.pathExtension == "app" && values?.isSymbolicLink != true && values?.isDirectory == true
                }
            }
        }
        return result
    }

    /// One app (also for an app dragged in), or nil when it cannot be uninstalled.
    public static func read(
        _ url: URL,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        system: URL = URL(fileURLWithPath: "/"),
        casks: [String: String]? = nil
    ) -> InstalledApp? {
        let url = url.standardizedFileURL
        let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
        let bundleID = info["CFBundleIdentifier"] as? String
        guard AppFolders.isUninstallable(url, bundleID: bundleID, home: home, system: system), let bundleID else { return nil }
        let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? url.deletingPathExtension()
            .lastPathComponent
        let source: InstalledApp.Source = if FileManager.default
            .fileExists(atPath: url.appendingPathComponent("Contents/_MASReceipt").path)
        {
            .appStore
        } else if let cask = (casks ?? homebrewCasks(home: home))[url.path] {
            .homebrew(cask: cask)
        } else {
            .other
        }
        return InstalledApp(
            url: url,
            name: name,
            bundleID: bundleID,
            version: info["CFBundleShortVersionString"] as? String,
            bytes: (try? DiskUsage.measure(url))?.bytes ?? 0,
            lastUsed: lastUsed(url),
            source: source,
            identity: FileIdentity(path: url.path)
        )
    }

    static func lastUsed(_ url: URL) -> Date? {
        NSMetadataItem(url: url)?.value(forAttribute: "kMDItemLastUsedDate") as? Date
    }

    /// Installed app path to Homebrew cask token, from each cask's install receipt. A receipt lists the
    /// app as `"Foo.app"` or `["Foo.app", {"target": "Bar.app"}]`, installed in the cask's appdir
    /// (`/Applications` unless configured).
    public static let defaultCaskrooms = [URL(fileURLWithPath: "/opt/homebrew/Caskroom"), URL(fileURLWithPath: "/usr/local/Caskroom")]

    public static func homebrewCasks(
        caskrooms: [URL] = defaultCaskrooms,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [String: String] {
        var result: [String: String] = [:]
        for room in caskrooms {
            for token in (try? FileManager.default.contentsOfDirectory(atPath: room.path)) ?? [] {
                let metadata = room.appendingPathComponent(token).appendingPathComponent(".metadata")
                guard let data = try? Data(contentsOf: metadata.appendingPathComponent("INSTALL_RECEIPT.json")),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let artifacts = json["uninstall_artifacts"] as? [[String: Any]]
                else { continue }
                let config = (try? Data(contentsOf: metadata.appendingPathComponent("config.json")))
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                let appdir = expand((config?["appdir"] as? String) ?? "/Applications", home: home)
                for artifact in artifacts {
                    for path in appPaths(artifact["app"], appdir: appdir, home: home) {
                        result[path] = token
                    }
                }
            }
        }
        return result
    }

    /// Paths an `app` artifact installs: each source name, renamed by a `{"target": …}` right after it.
    private static func appPaths(_ value: Any?, appdir: String, home: URL) -> [String] {
        let entries: [Any] = (value as? [Any]) ?? value.map { [$0] } ?? []
        var paths: [String] = []
        var index = 0
        while index < entries.count {
            defer { index += 1 }
            guard let source = entries[index] as? String else { continue }
            var path = URL(fileURLWithPath: appdir).appendingPathComponent(URL(fileURLWithPath: source).lastPathComponent).path
            if index + 1 < entries.count, let options = entries[index + 1] as? [String: Any], let target = options["target"] as? String {
                index += 1
                let expanded = expand(target, home: home)
                path = expanded.hasPrefix("/") ? expanded : URL(fileURLWithPath: appdir).appendingPathComponent(expanded).path
            }
            paths.append(URL(fileURLWithPath: path).standardizedFileURL.path)
        }
        return paths
    }

    private static func expand(_ path: String, home: URL) -> String {
        path == "~" ? home.path : (path.hasPrefix("~/") ? home.path + path.dropFirst(1) : path)
    }

    /// Where an app with this bundle ID is installed, as Launch Services knows it (any volume), without
    /// copies in a Trash or registrations of apps that are gone.
    public static func installations(of bundleID: String) -> [URL] {
        guard let urls = LSCopyApplicationURLsForBundleIdentifier(bundleID as CFString, nil)?.takeRetainedValue() as? [URL] else {
            return []
        }
        return urls.map(\.standardizedFileURL).filter { url in
            !url.pathComponents.contains(".Trash") && !url.pathComponents.contains(".Trashes")
                && FileManager.default.fileExists(atPath: url.path)
        }
    }

    /// Bundle IDs of every installed app, lowercased (apps anywhere in the app folders, Apple's included).
    public static func installedBundleIDs(home: URL, system: URL = URL(fileURLWithPath: "/")) -> Set<String> {
        var ids = Set<String>()
        var roots = AppFolders.roots(home: home, system: system)
        roots.append(system.appendingPathComponent("System/Applications"))
        for root in roots {
            for url in bundles(in: root) {
                let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
                if let id = info?["CFBundleIdentifier"] as? String {
                    ids.insert(id.lowercased())
                }
            }
        }
        return ids
    }
}

/// Files and folders an app leaves in the Library folders.
public struct AppLeftover: Sendable, Identifiable, Equatable {
    public enum Kind: String, Sendable {
        case appSupport, caches, preferences, savedState, webData, logs, launchAgent, cookies, containers, groupContainers
        case appScripts, systemSupport, systemLaunchItem, systemPreferences, helperTool
    }

    public enum Match: Sendable {
        /// Named after the app's bundle ID: certainly the app's.
        case bundleID
        /// Named after the app: most likely the app's, chosen by the user.
        case name
        /// Starts with the app's bundle ID (`<id>.helper.plist`) or shares it under a team prefix: maybe
        /// another app of the same maker, chosen by the user.
        case related
    }

    public var id: String {
        url.path
    }

    public let url: URL
    public let bytes: UInt64
    public let kind: Kind
    public let match: Match
    public let identity: FileIdentity?

    public init(url: URL, bytes: UInt64, kind: Kind, match: Match, identity: FileIdentity?) {
        self.url = url
        self.bytes = bytes
        self.kind = kind
        self.match = match
        self.identity = identity
    }

    /// Outside home (`/Library`): listed only, removing it needs an administrator.
    public var isSystem: Bool {
        [.systemSupport, .systemLaunchItem, .systemPreferences, .helperTool].contains(kind)
    }
}

/// Finds what an app left in the Library folders, by exact bundle ID or exact app name only.
public enum AppLeftovers {
    /// The app's own folders in home, and `/Library` items (listed only).
    public static func find(
        bundleID: String,
        name: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        system: URL = URL(fileURLWithPath: "/"),
        includeContainers: Bool
    ) -> [AppLeftover] {
        guard AppFolders.isValidBundleID(bundleID) else { return [] }
        let library = home.appendingPathComponent("Library")
        let id = bundleID
        var candidates: [(String, AppLeftover.Kind, AppLeftover.Match)] = [
            ("Application Support/\(id)", .appSupport, .bundleID),
            ("Caches/\(id)", .caches, .bundleID),
            ("Preferences/\(id).plist", .preferences, .bundleID),
            ("Saved Application State/\(id).savedState", .savedState, .bundleID),
            ("HTTPStorages/\(id)", .webData, .bundleID),
            ("HTTPStorages/\(id).binarycookies", .webData, .bundleID),
            ("WebKit/\(id)", .webData, .bundleID),
            ("Logs/\(id)", .logs, .bundleID),
            ("Cookies/\(id).binarycookies", .cookies, .bundleID),
            ("Application Scripts/\(id)", .appScripts, .bundleID)
        ]
        if includeContainers {
            candidates.append(("Containers/\(id)", .containers, .bundleID))
            candidates.append(("Group Containers/group.\(id)", .groupContainers, .bundleID))
        }
        // The app's name is only trusted where apps name their own folders, and never a generic one.
        if name.count >= 3, !name.contains("/"), !genericNames.contains(name.lowercased()) {
            candidates.append(("Application Support/\(name)", .appSupport, .name))
            candidates.append(("Caches/\(name)", .caches, .name))
            candidates.append(("Logs/\(name)", .logs, .name))
        }
        var found = candidates.compactMap { relative, kind, match in
            leftover(library.appendingPathComponent(relative), kind: kind, match: match, home: home)
        }
        found += launchAgents(in: library.appendingPathComponent("LaunchAgents"), id: id, home: home)
        found += byHostPreferences(in: library.appendingPathComponent("Preferences/ByHost"), id: id, home: home)
        if includeContainers {
            found += teamGroupContainers(in: library.appendingPathComponent("Group Containers"), id: id, home: home)
        }
        found += systemLeftovers(bundleID: id, name: name, system: system)
        var seen = Set<String>()
        return found.filter { seen.insert($0.url.path.lowercased()).inserted }.sorted { $0.bytes > $1.bytes }
    }

    /// Folder names too common to belong to one app.
    static let genericNames: Set<String> = ["app", "apps", "data", "cache", "caches", "logs", "temp", "tmp", "support", "code", "helper"]

    private static func leftover(_ url: URL, kind: AppLeftover.Kind, match: AppLeftover.Match, home: URL) -> AppLeftover? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else { return nil }
        // Exact spelling only: on a case-insensitive disk `Caches/Foo` would also find `caches/foo`.
        guard FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path, matching: url.lastPathComponent),
              url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path else { return nil }
        if url.path.hasPrefix(home.path + "/"), ProtectedPaths(home: home).denies(url) {
            return nil
        }
        return AppLeftover(
            url: url, bytes: (try? DiskUsage.measure(url))?.bytes ?? 0, kind: kind, match: match, identity: FileIdentity(path: url.path)
        )
    }

    /// `<id>.plist` (the app's own) and `<id>.<name>.plist` (a helper, or another app of the same maker).
    private static func launchAgents(in folder: URL, id: String, home: URL) -> [AppLeftover] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { name in
            let match: AppLeftover.Match
            if name == id + ".plist" {
                match = .bundleID
            } else if name.hasPrefix(id + "."), name.hasSuffix(".plist") {
                match = .related
            } else {
                return nil
            }
            return leftover(folder.appendingPathComponent(name), kind: .launchAgent, match: match, home: home)
        }
    }

    /// `<id>.<host UUID>.plist`: the app's settings for this Mac.
    private static func byHostPreferences(in folder: URL, id: String, home: URL) -> [AppLeftover] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { name in
            guard name.hasPrefix(id + "."), name.hasSuffix(".plist") else { return false }
            let host = name.dropFirst(id.count + 1).dropLast(".plist".count)
            return UUID(uuidString: String(host)) != nil || (host.count == 12 && host.allSatisfy(\.isHexDigit))
        }
        .compactMap { leftover(folder.appendingPathComponent($0), kind: .preferences, match: .bundleID, home: home) }
    }

    /// `<TEAMID>.<id>` group containers (ten-character team prefix).
    private static func teamGroupContainers(in folder: URL, id: String, home: URL) -> [AppLeftover] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { name in
            guard name.hasSuffix("." + id) else { return false }
            let team = name.dropLast(id.count + 1)
            return team.count == 10 && team.allSatisfy { $0.isUppercase || $0.isNumber }
        }
        .compactMap { leftover(folder.appendingPathComponent($0), kind: .groupContainers, match: .related, home: home) }
    }

    /// What the app put in `/Library`: shown so the user knows, never removed by Osin.
    private static func systemLeftovers(bundleID id: String, name: String, system: URL) -> [AppLeftover] {
        let library = system.appendingPathComponent("Library")
        var found: [AppLeftover] = []
        for (relative, kind) in [
            ("Application Support/\(id)", AppLeftover.Kind.systemSupport),
            ("Preferences/\(id).plist", .systemPreferences)
        ] {
            let url = library.appendingPathComponent(relative)
            if FileManager.default.fileExists(atPath: url.path) {
                found.append(AppLeftover(
                    url: url,
                    bytes: (try? DiskUsage.measure(url))?.bytes ?? 0,
                    kind: kind,
                    match: .bundleID,
                    identity: nil
                ))
            }
        }
        if name.count >= 3, !genericNames.contains(name.lowercased()) {
            let url = library.appendingPathComponent("Application Support/\(name)")
            if FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path, matching: name) {
                found.append(AppLeftover(
                    url: url,
                    bytes: (try? DiskUsage.measure(url))?.bytes ?? 0,
                    kind: .systemSupport,
                    match: .name,
                    identity: nil
                ))
            }
        }
        for (folder, kind) in [
            ("LaunchAgents", AppLeftover.Kind.systemLaunchItem),
            ("LaunchDaemons", .systemLaunchItem),
            ("PrivilegedHelperTools", .helperTool)
        ] {
            let url = library.appendingPathComponent(folder)
            for entry in (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
                where entry == id || entry.hasPrefix(id + ".")
            {
                let item = url.appendingPathComponent(entry)
                found.append(AppLeftover(
                    url: item,
                    bytes: (try? DiskUsage.measure(item))?.bytes ?? 0,
                    kind: kind,
                    match: .bundleID,
                    identity: nil
                ))
            }
        }
        return found
    }

    // MARK: Apps no longer installed

    /// The bundle ID a Library entry is named after (`com.foo.bar`, `com.foo.bar.plist`, `….savedState`,
    /// `….binarycookies`), or nil for anything else. Apple's and group names are never returned.
    public static func bundleID(fromEntry name: String) -> String? {
        var id = name
        for suffix in [".plist", ".savedState", ".binarycookies"] where id.hasSuffix(suffix) {
            id = String(id.dropLast(suffix.count))
        }
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts.allSatisfy({ part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        }) else { return nil }
        // A reverse-DNS name starts with a short top-level domain such as com, org, io, net, dev.
        guard let first = parts.first, (2 ... 4).contains(first.count), first.allSatisfy(\.isLetter) else { return nil }
        let lower = id.lowercased()
        guard !lower.hasPrefix("com.apple."), !lower.hasPrefix("group."), !lower.hasPrefix("systemgroup.") else { return nil }
        return id
    }

    /// Whether no installed app owns `id`: not installed, not a helper of an installed app
    /// (`com.foo.app.ShipIt`), and unknown to Launch Services (which also knows apps elsewhere).
    public static func isOrphaned(_ id: String, installed: Set<String>, registered: (String) -> Bool = isRegistered) -> Bool {
        let lower = id.lowercased()
        if installed.contains(lower) || installed.contains(where: { lower.hasPrefix($0 + ".") }) {
            return false
        }
        // The ID itself and every shorter owner it could be a helper of (`com.foo.app` for
        // `com.foo.app.ShipIt`), including apps on other volumes that only Launch Services knows.
        let parts = id.split(separator: ".")
        for count in stride(from: parts.count, through: 3, by: -1) where registered(parts.prefix(count).joined(separator: ".")) {
            return false
        }
        return true
    }

    /// Whether Launch Services knows an app with this bundle ID anywhere on the Mac.
    @Sendable public static func isRegistered(_ id: String) -> Bool {
        !AppInventory.installations(of: id).isEmpty
    }
}

extension FileManager {
    /// Whether `folder` holds an entry spelled exactly `name` (case must match; Unicode forms compare equal).
    func contentsOfDirectory(atPath folder: String, matching name: String) -> Bool {
        ((try? contentsOfDirectory(atPath: folder)) ?? []).contains(name)
    }
}
