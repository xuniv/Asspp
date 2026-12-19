import Foundation
#if canImport(Darwin)
    import Darwin
#else
    import Glibc
#endif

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
            // URL resource values may still describe the previous file after
            // replacement. Check the open descriptor and read those same bytes.
            guard url.isFileURL else { throw IPAUpdateError.invalidPairing }
            let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { throw IPAUpdateError.invalidPairing }
            let input = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? input.close() }
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
                  info.st_size > 0, info.st_size <= Self.limit else { throw IPAUpdateError.invalidPairing }
            let size = Int(info.st_size)
            var data = Data(capacity: size)
            while data.count < size {
                guard let chunk = try input.read(upToCount: size - data.count), !chunk.isEmpty else {
                    throw IPAUpdateError.invalidPairing
                }
                data.append(chunk)
            }
            guard (try input.read(upToCount: 1))?.isEmpty != false else { throw IPAUpdateError.invalidPairing }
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
