import Foundation

enum IPAUpdateError: LocalizedError {
    case invalidPairing, vpnUnavailable, connection, lookup, notInstalled, notNewer, staging, rejected, unconfirmed

    var errorDescription: String? {
        switch self {
        case .invalidPairing: String(localized: "Choose a valid remote pairing file for this device.")
        case .vpnUnavailable: String(localized: "Connect LocalDevVPN with its default settings, then try again.")
        case .connection: String(localized: "Could not reach the paired device. Check LocalDevVPN and import a fresh pairing file for this device.")
        case .lookup: String(localized: "Could not check the installed version. Reconnect LocalDevVPN and try again.")
        case .notInstalled: String(localized: "This app is not installed. Use Install via OTA for a new installation.")
        case .notNewer: String(localized: "The installed app is already at this version or newer. Choose a newer IPA.")
        case .staging: String(localized: "Could not transfer the IPA. Check free space and keep LocalDevVPN connected.")
        case .rejected: String(localized: "iOS did not complete the update. Check the signature, original App Store license and device compatibility.")
        case .unconfirmed: String(localized: "The update was submitted, but the installed build could not be confirmed. Check the app before retrying.")
        }
    }
}

/// One app, selected by its validated main bundle ID. Never remove an existing app.
protocol IPAUpdateDevice: AnyObject {
    func installed(_ bundleID: String) throws -> IPAUpdate.Version?
    func open(_ path: String) throws
    func write(_ data: Data) throws
    func close() throws
    func upgrade(_ path: String, bundleID: String) throws
    func removeStagingFile(_ path: String)
}

enum IPAUpdate {
    struct Version: Sendable, Equatable {
        let version: String?
        let build: String

        func isNewer(than installed: Version) -> Bool {
            if let version, let previous = installed.version {
                let order = DownloadVersion.compare(version, previous)
                if order != .orderedSame { return order == .orderedDescending }
            }
            return DownloadVersion.compare(build, installed.build) == .orderedDescending
        }
    }

    enum Stage: Sendable, Equatable {
        case connecting, checking, transferring(Int), upgrading, verifying, completed
    }

    static func productURL(id: Int64, country: String?) -> URL? {
        guard id > 0 else { return nil }
        let region = country.flatMap { code in
            code.utf8.count == 2 && code.utf8.allSatisfy { (65 ... 90).contains($0) || (97 ... 122).contains($0) }
                ? code.lowercased() + "/" : nil
        } ?? ""
        return URL(string: "https://apps.apple.com/\(region)app/id\(id)")
    }

    static let chunkSize = 1024 * 1024

    // The same connection is used for the upload and upgrade. Read a fresh
    // installation record afterwards, even when the service reports success.
    static func run(file: URL, metadata: InstallationProtocol.ImportedMetadata, device: IPAUpdateDevice,
                    progress: (Stage) -> Void) throws {
        let target = Version(version: metadata.version, build: metadata.build)
        let bundleID = metadata.bundleID
        progress(.checking)
        try Task.checkCancellation()
        guard let current = try device.installed(bundleID) else { throw IPAUpdateError.notInstalled }
        guard target.isNewer(than: current) else { throw IPAUpdateError.notNewer }

        let path = "PublicStaging/Asspp-\(UUID().uuidString).ipa"
        try Task.checkCancellation()
        try device.open(path)
        defer { device.removeStagingFile(path) }
        do {
            try transfer(file, to: device, progress: progress)
        } catch {
            try? device.close()
            throw error
        }
        try device.close()
        try Task.checkCancellation()
        // Do not apply an older version if an automatic update raced a long copy.
        guard let latest = try device.installed(bundleID) else { throw IPAUpdateError.notInstalled }
        guard target.isNewer(than: latest) else { throw IPAUpdateError.notNewer }
        try Task.checkCancellation()
        progress(.upgrading)
        try device.upgrade(path, bundleID: bundleID)
        progress(.verifying)
        guard let result = try? device.installed(bundleID), result.build == target.build,
              target.version == nil || result.version == target.version else { throw IPAUpdateError.unconfirmed }
        progress(.completed)
    }

    private static func transfer(_ file: URL, to device: IPAUpdateDevice, progress: (Stage) -> Void) throws {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        let total = try input.seekToEnd()
        guard total > 0 else { throw IPAUpdateError.staging }
        try input.seek(toOffset: 0)
        var sent: UInt64 = 0
        var percent = 0
        progress(.transferring(0))
        while sent < total {
            try Task.checkCancellation()
            let requested = Int(min(UInt64(chunkSize), total - sent))
            guard let bytes = try input.read(upToCount: requested), !bytes.isEmpty else { throw IPAUpdateError.staging }
            try device.write(bytes)
            sent += UInt64(bytes.count)
            let next = Int(Double(sent) * 100 / Double(total))
            if next != percent {
                progress(.transferring(next))
                percent = next
            }
        }
        guard (try input.read(upToCount: 1))?.isEmpty != false else { throw IPAUpdateError.staging }
    }
}
