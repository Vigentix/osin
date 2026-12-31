import Foundation

/// Lists what starts by itself, from the launchd folders and from inside installed apps. Read only.
public enum StartupInventory {
    /// Makers whose tools may keep the user on a work network or a managed Mac compliant.
    static let sensitivePrefixes = [
        "com.paloaltonetworks.", "com.cloudflare.", "com.vmware.", "com.cisco.", "com.crowdstrike.", "com.sentinelone.",
        "com.jamf.", "com.jamfsoftware.", "com.microsoft.wdav", "com.microsoft.intune", "com.microsoft.fresno", "com.zscaler.",
        "com.fortinet.", "com.sophos.", "com.kandji.", "com.tailscale.", "io.tailscale.", "com.wireguard.", "net.openvpn.",
        "org.openvpn.", "com.amazonaws.acvc.", "com.okta.", "com.netskope."
    ]

    public static func items(home: URL, system: URL = URL(fileURLWithPath: "/")) -> [StartupItem] {
        let folders: [(URL, StartupItem.Kind)] = [
            (home.appendingPathComponent("Library/LaunchAgents"), .userAgent),
            (system.appendingPathComponent("Library/LaunchAgents"), .sharedAgent),
            (system.appendingPathComponent("Library/LaunchDaemons"), .daemon)
        ]
        return folders.flatMap { folder, kind in
            let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            return files.filter { $0.hasSuffix(".plist") }
                .compactMap { read(folder.appendingPathComponent($0), kind: kind) }
                .sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
        }
    }

    /// Labels come from files any app can write and end up in commands, one of them run as an administrator.
    public static func isValidLabel(_ label: String) -> Bool {
        !label.isEmpty && label.utf8.count <= 255 && label.unicodeScalars.allSatisfy { scalar in
            switch scalar {
            case "a" ... "z", "A" ... "Z", "0" ... "9", ".", "_", "@", "-": true
            default: false
            }
        }
    }

    /// Helpers in `Contents/Library/LoginItems` of the apps in the app folders.
    public static func loginHelpers(home: URL, system: URL = URL(fileURLWithPath: "/")) -> [LoginHelper] {
        AppFolders.roots(home: home, system: system).flatMap(AppInventory.bundles).flatMap { app in
            let folder = app.appendingPathComponent("Contents/Library/LoginItems")
            let helpers = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            return helpers.filter { $0.hasSuffix(".app") }.sorted().map { helper in
                LoginHelper(
                    url: folder.appendingPathComponent(helper),
                    appURL: app,
                    appName: app.deletingPathExtension().lastPathComponent
                )
            }
        }
        .sorted { ($0.appName.lowercased(), $0.id) < ($1.appName.lowercased(), $1.id) }
    }

    /// Nil for Apple's own items.
    private static func read(_ url: URL, kind: StartupItem.Kind) -> StartupItem? {
        let fileName = url.deletingPathExtension().lastPathComponent
        let contents = (try? Data(contentsOf: url))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        guard let contents, let label = contents["Label"] as? String else {
            guard !isApples(fileName) else { return nil }
            return StartupItem(url: url, kind: kind, label: nil, name: fileName, isSensitive: isSensitive(fileName), problem: .unreadable)
        }
        guard !isApples(label) else { return nil }
        let program = (contents["Program"] as? String) ?? (contents["ProgramArguments"] as? [String])?.first
        let app = program.flatMap(outermostApp)
        let valid = isValidLabel(label)
        return StartupItem(
            url: url,
            kind: kind,
            label: valid ? label : nil,
            program: program,
            appURL: app,
            name: app?.deletingPathExtension().lastPathComponent ?? (valid ? label : fileName),
            disabledByDefault: contents["Disabled"] as? Bool ?? false,
            programMissing: program.map(isMissing) ?? false,
            isSensitive: isSensitive(label),
            problem: valid ? nil : .invalidLabel
        )
    }

    private static func isApples(_ label: String) -> Bool {
        label.lowercased().hasPrefix("com.apple.")
    }

    private static func isSensitive(_ label: String) -> Bool {
        let label = label.lowercased()
        return sensitivePrefixes.contains { label.hasPrefix($0) }
    }

    private static func outermostApp(_ program: String) -> URL? {
        guard program.hasPrefix("/") else { return nil }
        let parts = program.split(separator: "/")
        guard let index = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        return URL(fileURLWithPath: "/" + parts[...index].joined(separator: "/"))
    }

    /// Only "no such file" counts: a folder the user may not enter says nothing about the program.
    private static func isMissing(_ program: String) -> Bool {
        guard program.hasPrefix("/") else { return false }
        var info = stat()
        return stat(program, &info) != 0 && errno == ENOENT
    }
}
