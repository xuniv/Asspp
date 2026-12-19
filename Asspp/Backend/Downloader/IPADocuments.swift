import Foundation
#if canImport(Darwin)
    import Darwin
#endif

/// Only completed IPA copies belong in the Files container. The download history
/// includes account records and needs to move as a unit with its package paths.
struct IPADocuments: Sendable {
    let documents: URL
    let support: URL

    var library: URL { support.appendingPathComponent("Library", isDirectory: true) }
    private var index: URL { support.appendingPathComponent("SharedIPAs.json") }
    private var manager: FileManager { .default }
    // A single private staging location also allows cleanup after interruption.
    private var staging: URL { support.appendingPathComponent("Sharing.tmp") }

    func prepareLibrary() throws {
        if !manager.fileExists(atPath: library.path) {
            try manager.createDirectory(at: support, withIntermediateDirectories: true)
            let old = documents.appendingPathComponent("Asspp", isDirectory: true)
            if manager.fileExists(atPath: old.path) {
                try checkDirectory(old)
                try manager.moveItem(at: old, to: library)
            } else {
                try manager.createDirectory(at: library, withIntermediateDirectories: false)
            }
        }
        try checkDirectory(library)
        #if os(iOS)
            var folder = library
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
        #endif
    }

    enum Folder: String, Codable, Sendable {
        case downloads = "Downloads"
        case imports = "Imports"
        case processed = "Processed"
    }

    struct Item: Sendable {
        let id: UUID
        let source: URL
        let folder: Folder
        let stem: String

        init(id: UUID, source: URL, folder: Folder, bundleID: String, version: String, prefix: String = "") {
            self.id = id
            self.source = source
            self.folder = folder
            let bundle = UnfairPlayExport.filenameComponent(bundleID, limit: 160)
            let version = UnfairPlayExport.filenameComponent(version, limit: 64)
            let kind = UnfairPlayExport.filenameComponent(prefix, limit: 20)
            stem = (prefix.isEmpty ? "" : kind) + "\(bundle)-v\(version)"
        }
    }

    /// A file that was edited or replaced in Files is no longer ours to delete.
    private struct Stamp: Codable, Equatable {
        let number: UInt64
        let size: UInt64
        let modified: Date

        init(_ file: URL) throws {
            let values = try FileManager.default.attributesOfItem(atPath: file.path)
            guard values[.type] as? FileAttributeType == .typeRegular,
                  let inode = values[.systemFileNumber] as? NSNumber,
                  let bytes = values[.size] as? NSNumber, bytes.uint64Value > 0,
                  let date = values[.modificationDate] as? Date else { throw CocoaError(.fileReadCorruptFile) }
            number = inode.uint64Value
            size = bytes.uint64Value
            modified = date
        }
    }

    private struct Record: Codable {
        let folder: Folder
        let stem: String
        let name: String
        let source: Stamp
        let copy: Stamp
    }

    private func checkDirectory(_ url: URL) throws {
        guard try manager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileWriteNoPermission)
        }
    }

    private func folder(_ kind: Folder) throws -> URL {
        let url = documents.appendingPathComponent(kind.rawValue, isDirectory: true)
        if !manager.fileExists(atPath: url.path) {
            try manager.createDirectory(at: url, withIntermediateDirectories: false)
        }
        try checkDirectory(url)
        return url
    }

    private func publish(_ item: Item) throws -> Record {
        guard item.source.pathExtension.lowercased() == "ipa" else { throw CocoaError(.fileReadCorruptFile) }
        let source = try Stamp(item.source)
        let directory = try folder(item.folder)
        var name = item.stem + ".ipa"
        var suffix = 1
        while manager.fileExists(atPath: directory.appendingPathComponent(name).path) {
            suffix += 1
            name = "\(item.stem) (\(suffix)).ipa"
        }
        let destination = directory.appendingPathComponent(name)
        // FileManager can use an APFS copy-on-write clone on the same volume.
        // Never hard-link an externally editable document to an installation input.
        defer { try? manager.removeItem(at: staging) }
        try manager.copyItem(at: item.source, to: staging)
        #if os(iOS)
            var file = staging
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try file.setResourceValues(values)
        #endif
        let copy = try Stamp(staging)
        guard copy.size == source.size, try Stamp(item.source) == source else { throw CocoaError(.fileReadCorruptFile) }
        try manager.moveItem(at: staging, to: destination)
        return Record(folder: item.folder, stem: item.stem, name: name, source: source, copy: copy)
    }

    /// Run on a serial worker. Preserve unrelated files and retry individual
    /// failures without blocking the rest of the library.
    func synchronize(_ items: [Item]) throws {
        try? manager.removeItem(at: staging)
        var records = [UUID: Record]()
        if manager.fileExists(atPath: index.path) {
            records = try JSONDecoder().decode([UUID: Record].self, from: Data(contentsOf: index))
        }
        let requested = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var failed = false
        for (id, record) in records {
            do {
                let directory = try folder(record.folder)
                let url = directory.appendingPathComponent(record.name)
                guard record.name == url.lastPathComponent, url.pathExtension == "ipa",
                      let actual = try? Stamp(url), actual == record.copy else {
                    records[id] = nil
                    continue
                }
                if let item = requested[id], item.folder == record.folder, item.stem == record.stem,
                   try Stamp(item.source) == record.source { continue }
                // Never recursively remove a directory substituted for a file.
                guard unlink(url.path) == 0 else { throw CocoaError(.fileWriteNoPermission) }
                records[id] = nil
            } catch { failed = true }
        }
        for item in items where records[item.id] == nil {
            do { records[item.id] = try publish(item) }
            catch { failed = true }
        }
        try JSONEncoder().encode(records).write(to: index, options: .atomic)
        if failed { throw CocoaError(.fileWriteUnknown) }
    }
}
