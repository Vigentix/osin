import Foundation

/// The two folders the Tidy page works in.
public enum TidyFolder: String, CaseIterable, Sendable {
    case downloads = "Downloads"
    case desktop = "Desktop"

    static let rulePrefix = "tidy."

    /// How the log names what Tidy did here.
    public var ruleID: String {
        Self.rulePrefix + rawValue.lowercased()
    }

    init?(ruleID: String) {
        guard let folder = Self.allCases.first(where: { $0.ruleID == ruleID }) else { return nil }
        self = folder
    }

    func url(home: URL) -> URL {
        home.resolvingSymlinksInPath().standardizedFileURL.appendingPathComponent(rawValue)
    }
}

/// What a file is, by its extension, and the folder such files are sorted into.
public enum TidyKind: String, CaseIterable, Sendable {
    case images, pdfs, documents, videos, audio, archives, installers, other

    private static let extensions: [TidyKind: Set<String>] = [
        .images: ["png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "tif", "tiff", "bmp", "svg", "avif", "raw", "cr2", "nef", "dng"],
        .pdfs: ["pdf"],
        .documents: [
            "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "txt", "rtf", "md", "csv", "tsv", "odt", "ods", "odp",
            "epub"
        ],
        .videos: ["mov", "mp4", "m4v", "mkv", "avi", "webm", "mpg", "mpeg"],
        .audio: ["mp3", "m4a", "wav", "aac", "flac", "aif", "aiff", "ogg", "opus"],
        .archives: ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst"],
        .installers: ["dmg", "pkg", "mpkg", "xip"]
    ]

    public init(fileName: String) {
        let ext = (fileName as NSString).pathExtension.lowercased()
        self = Self.extensions.first { $0.value.contains(ext) }?.key ?? .other
    }

    /// The same in every language, so files stay findable when the language changes.
    public var folderName: String {
        switch self {
        case .images: "Images"
        case .pdfs: "PDFs"
        case .documents: "Documents"
        case .videos: "Videos"
        case .audio: "Audio"
        case .archives: "Archives"
        case .installers: "Installers"
        case .other: "Other"
        }
    }
}

/// A loose file in Downloads or on the Desktop, as it was when listed.
public struct TidyItem: Sendable, Identifiable, Equatable {
    public var id: String {
        url.path
    }

    public var kind: TidyKind {
        TidyKind(fileName: url.lastPathComponent)
    }

    public let url: URL
    public let bytes: UInt64
    /// Last change to the contents; a file edited since is left alone.
    public let modified: Date
    /// The later of modified and added to the folder.
    public let date: Date
    public let identity: FileIdentity

    public init(url: URL, bytes: UInt64, modified: Date, date: Date, identity: FileIdentity) {
        self.url = url
        self.bytes = bytes
        self.modified = modified
        self.date = date
        self.identity = identity
    }
}

/// Lists what can be tidied. Read only; macOS may ask the user for access to the folder.
public enum TidyScanner {
    static let partialExtensions: Set<String> = ["crdownload", "part", "partial", "download", "opdownload", "aria2", "tmp"]

    /// Files directly in the folder, newest first. Folders (apps and other bundles included), hidden files,
    /// links, aliases, downloads in progress and anything newer than `minAgeDays` are left out.
    public static func scan(
        _ folder: TidyFolder,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        minAgeDays: Int,
        now: Date = Date(),
        dateAdded: (URL) -> Date? = { try? $0.resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate }
    ) throws -> [TidyItem] {
        let root = folder.url(home: home)
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        guard Cleaner.hasNoLinks(root) else { throw CleanupFailure(url: root, kind: .throughSymbolicLink) }
        let present = Set(names)
        let cutoff = now.addingTimeInterval(-Double(minAgeDays) * 86400)
        return names.compactMap { name -> TidyItem? in
            guard !name.hasPrefix("."), !partialExtensions.contains((name as NSString).pathExtension.lowercased()),
                  !partialExtensions.contains(where: { present.contains("\(name).\($0)") })
            else { return nil }
            let url = root.appendingPathComponent(name)
            guard let file = RegularFile(path: url.path),
                  let values = try? url.resourceValues(forKeys: [.isHiddenKey, .isAliasFileKey]),
                  values.isHidden != true, values.isAliasFile != true
            else { return nil }
            let date = max(file.modified, dateAdded(url) ?? file.modified)
            guard minAgeDays == 0 || date <= cutoff else { return nil }
            return TidyItem(url: url, bytes: file.bytes, modified: file.modified, date: date, identity: file.identity)
        }
        .sorted { ($0.date, $1.id) > ($1.date, $0.id) }
    }
}

/// A regular file read with `lstat`; nil for anything else (folders, links) or nothing.
struct RegularFile {
    let identity: FileIdentity
    let modified: Date
    let bytes: UInt64

    init?(path: String) {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        identity = FileIdentity(device: Int64(info.st_dev), inode: UInt64(info.st_ino))
        modified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
        bytes = UInt64(max(0, info.st_size))
    }
}
