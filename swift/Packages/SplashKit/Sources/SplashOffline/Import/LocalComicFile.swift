import Foundation

/// Comic container types the Import folder accepts. Only `isViewable` formats can be read in the app: CBZ/ZIP
/// pages and PDF have extractors; RAR and 7z do not yet, so those files are reported but cannot be opened.
public enum LocalComicFormat: String, CaseIterable, Sendable {
    case cbz, zip, pdf, epub, cbr, rar, cb7
    case sevenZip = "7z"

    public init?(fileURL: URL) {
        self.init(rawValue: fileURL.pathExtension.lowercased())
    }

    public var isViewable: Bool {
        switch self {
        case .cbz, .zip, .pdf, .epub: true
        case .cbr, .rar, .cb7, .sevenZip: false
        }
    }
}

/// One comic file in the Import folder. `relativePath` is kept as-is so the library / series / file layout
/// the user copied survives into the report and the download path.
public struct LocalComicFile: Hashable, Sendable {
    public let relativePath: String
    public let url: URL
    public let sizeBytes: Int64
    public let modified: Date

    public init(relativePath: String, url: URL, sizeBytes: Int64, modified: Date) {
        self.relativePath = relativePath
        self.url = url
        self.sizeBytes = sizeBytes
        self.modified = modified
    }
}

/// Walks the Import folder. Hidden files (`.DS_Store` and the like) and unknown types are ignored.
public struct LocalComicScanner: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public func scan() throws -> [LocalComicFile] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        else { return [] }
        var files: [LocalComicFile] = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, LocalComicFormat(fileURL: url) != nil else { continue }
            files.append(LocalComicFile(
                relativePath: relativePath(of: url), url: url,
                sizeBytes: Int64(values.fileSize ?? 0), modified: values.contentModificationDate ?? .distantPast))
        }
        return files.sorted { $0.relativePath < $1.relativePath }
    }

    /// Removes folders left empty after files were moved out. Post-order, so a parent emptied by removing its
    /// children is removed too. The root itself is kept.
    public func removeEmptyFolders() throws {
        try removeEmptyFolders(in: root)
    }

    @discardableResult
    private func removeEmptyFolders(in folder: URL) throws -> Bool {
        let fileManager = FileManager.default
        let children = try fileManager.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [])
        for child in children where try child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            try removeEmptyFolders(in: child)
        }
        let isEmpty = try fileManager.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).isEmpty
        if isEmpty, folder != root {
            try fileManager.removeItem(at: folder)
            return true
        }
        return false
    }

    /// Path below the Import root, without a leading slash, so it reads as the user's own folder layout.
    private func relativePath(of url: URL) -> String {
        let rootPath = root.standardizedFileURL.path(percentEncoded: false)
        let fullPath = url.standardizedFileURL.path(percentEncoded: false)
        guard fullPath.hasPrefix(rootPath) else { return fullPath }
        return String(fullPath.dropFirst(rootPath.count).drop(while: { $0 == "/" }))
    }
}
