import Foundation

/// The original remote pairing plist lives outside the document sharing container.
/// Read it again for each device session, including after an app restart.
struct PairingFile: Sendable {
    private let directory: URL
    private var file: URL { directory.appendingPathComponent("pairingFile.plist") }
    private static let limit = 256 * 1024

    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Asspp/Pairing", isDirectory: true)) {
        self.directory = directory
    }

    var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

    private func read(_ url: URL) throws -> Data {
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, (1 ... Self.limit).contains(size) else { throw IPAUpdateError.invalidPairing }
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            guard let data = try input.read(upToCount: Self.limit + 1), data.count == size else { throw IPAUpdateError.invalidPairing }
            return data
        } catch {
            throw IPAUpdateError.invalidPairing
        }
    }

    func load() throws -> Data { try read(file) }

    func replace(from source: URL, validate: (Data) throws -> Void) throws {
        #if os(iOS)
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        #endif
        let data = try read(source)
        try validate(data)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            #if os(iOS)
                var folder = directory
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try folder.setResourceValues(values)
                try data.write(to: file, options: [.atomic, .completeFileProtection])
            #else
                try data.write(to: file, options: .atomic)
            #endif
        } catch {
            throw IPAUpdateError.pairingStorage
        }
    }

    func remove() throws {
        guard exists else { return }
        do { try FileManager.default.removeItem(at: file) }
        catch { throw IPAUpdateError.pairingStorage }
    }
}
