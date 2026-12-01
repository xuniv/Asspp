import Foundation

enum UnfairPlayExport {
    static func namedLink(for source: URL, bundleID: String, version: String, stripped: Bool) throws -> URL {
        let prefix = stripped ? "decrypted-redacted" : "decrypted"
        let bundle = filenameComponent(bundleID, limit: 160)
        let version = filenameComponent(version, limit: 64)
        let directory = source.deletingLastPathComponent().appendingPathComponent("Export", isDirectory: true)
        let destination = directory.appendingPathComponent("\(prefix)-\(bundle)-v\(version).ipa")

        // All export actions can share the same named file without copying the IPA
        // or changing the library path used by previously saved artifacts.
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw error }
        }
        do {
            try manager.linkItem(at: source, to: destination)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            let values = try destination.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw error }
        }
        return destination
    }

    private static func filenameComponent(_ value: String, limit: Int) -> String {
        let bytes = value.trimmingCharacters(in: .whitespacesAndNewlines).utf8.prefix(limit).map { byte -> UInt8 in
            switch byte {
            case 45, 46, 95, 48 ... 57, 65 ... 90, 97 ... 122: byte
            default: 45
            }
        }
        return bytes.isEmpty ? "unknown" : String(decoding: bytes, as: UTF8.self)
    }
}
