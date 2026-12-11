import AppKit
import Darwin
import UniformTypeIdentifiers

/// What a file is, for the treemap colors and the legend.
enum UsageKind: Int, CaseIterable, Identifiable {
    case video, audio, image, archive, app, code, document, other, folder, hidden

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .video: String(localized: "Video")
        case .audio: String(localized: "Zvuk")
        case .image: String(localized: "Obrázky")
        case .archive: String(localized: "Archivy a obrazy disků")
        case .app: String(localized: "Aplikace")
        case .code: String(localized: "Vývoj")
        case .document: String(localized: "Dokumenty")
        case .other: String(localized: "Ostatní soubory")
        case .folder: String(localized: "Složky")
        case .hidden: String(localized: "Systém a nepřístupné")
        }
    }

    /// Kinds shown in the legend (folders and the unscanned rest explain themselves).
    static let legend: [UsageKind] = [.video, .audio, .image, .archive, .app, .code, .document, .other]

    var color: NSColor {
        switch self {
        case .video: NSColor(srgbRed: 0.89, green: 0.35, blue: 0.40, alpha: 1)
        case .audio: NSColor(srgbRed: 0.93, green: 0.58, blue: 0.25, alpha: 1)
        case .image: NSColor(srgbRed: 0.89, green: 0.76, blue: 0.27, alpha: 1)
        case .archive: NSColor(srgbRed: 0.61, green: 0.45, blue: 0.85, alpha: 1)
        case .app: NSColor(srgbRed: 0.30, green: 0.62, blue: 0.95, alpha: 1)
        case .code: NSColor(srgbRed: 0.33, green: 0.75, blue: 0.62, alpha: 1)
        case .document: NSColor(srgbRed: 0.45, green: 0.78, blue: 0.36, alpha: 1)
        case .other: NSColor(srgbRed: 0.56, green: 0.60, blue: 0.66, alpha: 1)
        case .folder: NSColor(srgbRed: 0.42, green: 0.48, blue: 0.58, alpha: 1)
        case .hidden: NSColor(srgbRed: 0.35, green: 0.35, blue: 0.37, alpha: 1)
        }
    }

    private static let codeExtensions: Set<String> = [
        "o", "a", "dylib", "so", "dll", "pdb", "class", "jar", "pyc", "swiftmodule", "swiftdoc", "pcm",
        "dSYM", "xcarchive", "ipa", "nupkg", "node", "wasm", "map", "lock", "sqlite", "db",
    ]

    static func forFile(named name: String) -> UsageKind {
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty else { return .other }
        if codeExtensions.contains(ext) { return .code }
        guard let type = UTType(filenameExtension: ext) else { return .other }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .archive) || type.conforms(to: .diskImage) { return .archive }
        if type.conforms(to: .application) || type.conforms(to: .executable) { return .app }
        if type.conforms(to: .sourceCode) || type.conforms(to: .script) || type.conforms(to: .json)
            || type.conforms(to: .xml) || type.conforms(to: .propertyList) { return .code }
        if type.conforms(to: .pdf) || type.conforms(to: .text) || type.conforms(to: .presentation)
            || type.conforms(to: .spreadsheet) || type.conforms(to: .compositeContent) { return .document }
        return .other
    }
}

/// One file or folder of the analysed tree. Sizes are the space actually taken on disk.
final class UsageNode: Identifiable {
    enum Role { case folder, file, smallFiles, unscanned }

    let name: String
    let role: Role
    /// For a file its type; for a folder the type taking the most space inside it.
    var kind: UsageKind
    var size: UInt64
    /// Files inside (for a folder, everything below it; for `smallFiles`, how many were merged).
    var fileCount: Int
    /// Largest first.
    var children: [UsageNode] = []
    weak var parent: UsageNode?
    /// Only for the root: the scanned folder.
    private let rootURL: URL?

    init(name: String, role: Role, kind: UsageKind, size: UInt64 = 0, fileCount: Int = 0, rootURL: URL? = nil) {
        self.name = name
        self.role = role
        self.kind = kind
        self.size = size
        self.fileCount = fileCount
        self.rootURL = rootURL
    }

    var isFolder: Bool { role == .folder }
    /// Something real on disk that can be shown in Finder or moved to the Trash.
    var isItem: Bool { role == .folder || role == .file }

    var url: URL {
        if let rootURL { return rootURL }
        guard let parent else { return URL(fileURLWithPath: name) }
        return isItem ? parent.url.appendingPathComponent(name, isDirectory: isFolder) : parent.url
    }

    var displayName: String {
        switch role {
        case .smallFiles: String(localized: "\(fileCount) menších souborů")
        case .unscanned: String(localized: "Systém, snímky a nepřístupné")
        default: rootURL.map { FileManager.default.displayName(atPath: $0.path) } ?? name
        }
    }

    /// Root first, self last.
    var ancestry: [UsageNode] {
        var chain = [self]
        while let p = chain[0].parent { chain.insert(p, at: 0) }
        return chain
    }

    func isDescendant(of other: UsageNode) -> Bool {
        var n: UsageNode? = self
        while let c = n { if c === other { return true }; n = c.parent }
        return false
    }

    /// Takes a child out of the tree and subtracts it from every folder above.
    func remove(_ child: UsageNode) {
        children.removeAll { $0 === child }
        var n: UsageNode? = self
        while let c = n {
            c.size -= min(c.size, child.size)
            c.fileCount -= min(c.fileCount, child.fileCount)
            n = c.parent
        }
    }
}

/// What to analyse.
struct UsageTarget: Hashable, Identifiable {
    var id: String { url.path }
    var title: String
    var url: URL
    var symbol: String
    /// A whole volume: what the scan can't reach is shown as "Systém, snímky a nepřístupné".
    var isVolume: Bool

    static var home: UsageTarget {
        UsageTarget(title: String(localized: "Domovská složka"), url: FileManager.default.homeDirectoryForCurrentUser,
                    symbol: "house", isVolume: false)
    }

    /// Mounted volumes. The startup disk is scanned through its data volume: the system volume is sealed
    /// and read-only, and the user's files live on the data volume (seen at /Users through firmlinks).
    static var volumes: [UsageTarget] {
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsRootFileSystemKey, .volumeIsLocalKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            let v = try? url.resourceValues(forKeys: Set(keys))
            let name = v?.volumeLocalizedName ?? url.lastPathComponent
            if v?.volumeIsRootFileSystem == true {
                let data = URL(fileURLWithPath: "/System/Volumes/Data", isDirectory: true)
                let scan = FileManager.default.fileExists(atPath: data.path) ? data : url
                return UsageTarget(title: name, url: scan, symbol: "internaldrive", isVolume: true)
            }
            return UsageTarget(title: name, url: url, symbol: v?.volumeIsLocal == false ? "server.rack" : "externaldrive",
                               isVolume: true)
        }
    }

    /// The volume mounted at `mountPoint` ("/" is scanned through its data volume).
    static func volume(at mountPoint: String) -> UsageTarget {
        let path = URL(fileURLWithPath: mountPoint).standardizedFileURL.path
        return volumes.first { URL(fileURLWithPath: path) == $0.url.standardizedFileURL
            || (path == "/" && $0.url.path == "/System/Volumes/Data") }
            ?? UsageTarget(title: FileManager.default.displayName(atPath: path), url: URL(fileURLWithPath: path),
                           symbol: "externaldrive", isVolume: true)
    }

    static func folder(_ url: URL) -> UsageTarget {
        UsageTarget(title: FileManager.default.displayName(atPath: url.path), url: url, symbol: "folder", isVolume: false)
    }
}

@MainActor
final class DiskUsageModel: ObservableObject {
    static let shared = DiskUsageModel()

    enum Phase: Equatable { case idle, scanning, done }

    @Published var phase: Phase = .idle
    @Published var target: UsageTarget = .home
    @Published private(set) var root: UsageNode?
    /// The folder the treemap shows.
    @Published var focus: UsageNode?
    @Published var selection: UsageNode?
    @Published private(set) var scannedFiles = 0
    @Published private(set) var scannedBytes: UInt64 = 0
    @Published private(set) var currentPath = ""
    /// Folders that couldn't be read (privacy protection, permissions).
    @Published private(set) var unreadable = 0
    @Published private(set) var duration: TimeInterval = 0
    /// Why the last scan ended without a result (the folder couldn't be read).
    @Published private(set) var failure: String?
    /// Bumped when the tree changes in place (an item moved to the Trash), so the treemap lays out again.
    @Published private(set) var revision = 0

    private var cancelFlag: CancelFlag?

    /// Starts a scan of `target` (or the current one).
    func scan(_ newTarget: UsageTarget? = nil) {
        if let newTarget { target = newTarget }
        cancelFlag?.cancelled = true
        let flag = CancelFlag()
        cancelFlag = flag
        root = nil
        focus = nil
        selection = nil
        scannedFiles = 0
        scannedBytes = 0
        unreadable = 0
        failure = nil
        currentPath = target.url.path
        phase = .scanning
        let target = target
        let start = Date()
        let report: @Sendable (Int, UInt64, String) -> Void = { [weak self] files, bytes, path in
            Task { @MainActor in
                guard let self, self.cancelFlag === flag else { return }
                self.scannedFiles = files
                self.scannedBytes = bytes
                self.currentPath = path
            }
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = DiskScanner.scan(target.url, cancel: flag, progress: report)
            if target.isVolume, let root = result.root { Self.addUnscanned(to: root, volume: target.url) }
            await MainActor.run { [weak self] in
                guard let self, self.cancelFlag === flag else { return }
                self.cancelFlag = nil
                guard let root = result.root, !flag.cancelled else {
                    if !flag.cancelled {
                        self.failure = String(localized: "Složku „\(target.url.path)“ se nepodařilo přečíst.")
                    }
                    self.phase = .idle
                    return
                }
                self.root = root
                self.focus = root
                self.unreadable = result.unreadable
                self.scannedFiles = root.fileCount
                self.duration = Date().timeIntervalSince(start)
                self.phase = .done
            }
        }
    }

    func cancel() {
        cancelFlag?.cancelled = true
        cancelFlag = nil
        phase = root == nil ? .idle : .done
    }

    /// Used space of the volume the scan didn't account for: the sealed system volume, snapshots,
    /// other volumes sharing the APFS container and folders that couldn't be read.
    nonisolated private static func addUnscanned(to root: UsageNode, volume: URL) {
        guard let v = try? volume.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacity, total > free else { return }
        let used = UInt64(total - free)
        // Below 1 % it's rounding noise, not worth a tile.
        guard used > root.size, used - root.size > used / 100 else { return }
        let rest = UsageNode(name: "", role: .unscanned, kind: .hidden, size: used - root.size)
        rest.parent = root
        root.size += rest.size
        root.children.append(rest)
        root.children.sort { $0.size > $1.size }
    }

    // MARK: Navigation

    func zoom(into node: UsageNode) {
        var n: UsageNode? = node
        while let c = n, !c.isFolder || c.children.isEmpty { n = c.parent }
        if let n { focus = n }
        selection = node === n ? nil : node
    }

    func zoomOut() {
        guard let f = focus, let p = f.parent else { return }
        focus = p
        selection = f
    }

    // MARK: Actions

    func reveal(_ node: UsageNode) {
        if node.isItem, node.parent != nil {
            NSWorkspace.shared.activateFileViewerSelecting([node.url])
        } else {
            NSWorkspace.shared.open(node.url)
        }
    }

    func open(_ node: UsageNode) {
        NSWorkspace.shared.open(node.url)
    }

    func copyPath(_ node: UsageNode) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(node.url.path, forType: .string)
    }

    func canTrash(_ node: UsageNode) -> Bool { node.isItem && node.parent != nil }

    /// Returns an error message, or nil when the item went to the Trash.
    func moveToTrash(_ node: UsageNode) -> String? {
        guard canTrash(node), let parent = node.parent else { return nil }
        do {
            try FileManager.default.trashItem(at: node.url, resultingItemURL: nil)
        } catch {
            return error.localizedDescription
        }
        parent.remove(node)
        if let f = focus, f.isDescendant(of: node) { focus = parent }
        if let s = selection, s.isDescendant(of: node) { selection = nil }
        revision += 1
        return nil
    }

    static var hasFullDiskAccess: Bool {
        // Readable only with Full Disk Access.
        let fd = Darwin.open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if fd >= 0 { close(fd); return true }
        return false
    }

    static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}

final class CancelFlag: @unchecked Sendable {
    var cancelled = false
}

/// Walks a folder with fts(3): one pass, no extra stat calls, stays on the folder's volume.
enum DiskScanner {
    struct Result {
        var root: UsageNode?
        var unreadable = 0
    }

    /// In every folder, at most this many files keep their own tile; the rest become one "smaller files" tile.
    static let filesPerFolder = 40

    static func scan(_ url: URL, cancel: CancelFlag,
                     progress: @escaping @Sendable (_ files: Int, _ bytes: UInt64, _ path: String) -> Void) -> Result {
        var result = Result()
        guard let cPath = strdup(url.path) else { return result }
        defer { free(cPath) }
        var paths: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        guard let fts = fts_open(&paths, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return result }
        defer { fts_close(fts) }

        /// Folders being walked, with their files until the folder is finished.
        var stack: [(node: UsageNode, files: [UsageNode], kinds: KindBytes)] = []
        /// Hard-linked files are counted once (Time Machine, some package managers).
        var seenLinks = Set<FileID>()
        var files = 0
        var bytes: UInt64 = 0
        var lastReport = Date.distantPast

        /// Finishes the innermost open folder and adds it to its parent (or makes it the root).
        func closeFolder() {
            guard let (node, folderFiles, kinds) = stack.popLast() else { return }
            finish(node, files: folderFiles)
            node.kind = kinds.dominant
            if let parent = stack.indices.last {
                stack[parent].kinds.add(kinds)
                node.parent = stack[parent].node
                stack[parent].node.children.append(node)
                stack[parent].node.size += node.size
                stack[parent].node.fileCount += node.fileCount
            } else {
                result.root = node
            }
        }

        while let entry = fts_read(fts) {
            if cancel.cancelled { return Result() }
            let e = entry.pointee
            let info = Int32(e.fts_info)
            switch info {
            case FTS_D:
                let node = UsageNode(name: stack.isEmpty ? url.lastPathComponent : name(of: entry), role: .folder,
                                     kind: .folder, rootURL: stack.isEmpty ? url : nil)
                node.size = allocated(e.fts_statp)
                stack.append((node, [], KindBytes()))

            case FTS_DP:
                closeFolder()

            case FTS_DNR, FTS_ERR:
                result.unreadable += 1
                // A folder that turns out unreadable after its FTS_D comes back as FTS_DNR instead of FTS_DP:
                // close it here, or every later entry lands in it and the root is never finished.
                if stack.count == Int(e.fts_level) + 1 { closeFolder() }

            case FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT:
                guard let st = e.fts_statp, !stack.isEmpty else { break }
                if st.pointee.st_nlink > 1, info == FTS_F,
                   !seenLinks.insert(FileID(dev: st.pointee.st_dev, ino: st.pointee.st_ino)).inserted {
                    break
                }
                let size = allocated(st)
                let fileName = name(of: entry)
                let node = UsageNode(name: fileName, role: .file, kind: UsageKind.forFile(named: fileName), size: size, fileCount: 1)
                stack[stack.count - 1].files.append(node)
                stack[stack.count - 1].kinds.add(node.kind, size)
                stack[stack.count - 1].node.size += size
                stack[stack.count - 1].node.fileCount += 1
                files += 1
                bytes += size
                if files % 2000 == 0, Date().timeIntervalSince(lastReport) > 0.15 {
                    lastReport = Date()
                    progress(files, bytes, String(cString: e.fts_path))
                }

            default:
                break // FTS_DC (cycle), FTS_DOT, FTS_NS (no stat): nothing to count
            }
        }
        return result
    }

    /// Bytes of each file kind below a folder, while it's being walked.
    private struct KindBytes {
        var bytes = [UInt64](repeating: 0, count: UsageKind.allCases.count)

        mutating func add(_ kind: UsageKind, _ size: UInt64) { bytes[kind.rawValue] += size }
        mutating func add(_ other: KindBytes) { for i in bytes.indices { bytes[i] += other.bytes[i] } }

        /// Empty folders stay `.folder`.
        var dominant: UsageKind {
            guard let i = bytes.indices.max(by: { bytes[$0] < bytes[$1] }), bytes[i] > 0 else { return .folder }
            return UsageKind(rawValue: i) ?? .folder
        }
    }

    private struct FileID: Hashable {
        var dev: dev_t
        var ino: ino_t
    }

    /// Sorts the folder's content and merges its smallest files into one tile.
    private static func finish(_ folder: UsageNode, files: [UsageNode]) {
        var files = files.sorted { $0.size > $1.size }
        if files.count > filesPerFolder {
            let rest = files[filesPerFolder...]
            let merged = UsageNode(name: "", role: .smallFiles, kind: .other,
                                   size: rest.reduce(0) { $0 + $1.size }, fileCount: rest.count)
            files.removeSubrange(filesPerFolder...)
            files.append(merged)
        }
        for f in files { f.parent = folder }
        folder.children.append(contentsOf: files)
        folder.children.sort { $0.size > $1.size }
    }

    private static func allocated(_ st: UnsafeMutablePointer<stat>?) -> UInt64 {
        guard let st else { return 0 }
        return UInt64(max(st.pointee.st_blocks, 0)) * 512
    }

    private static func name(of entry: UnsafeMutablePointer<FTSENT>) -> String {
        // The name is the end of the path (fts_name is a variable-length C array Swift can't address).
        let e = entry.pointee
        let length = Int(e.fts_namelen)
        let start = UnsafeRawPointer(e.fts_path).advanced(by: Int(e.fts_pathlen) - length)
        return String(decoding: UnsafeRawBufferPointer(start: start, count: length), as: UTF8.self)
    }
}
