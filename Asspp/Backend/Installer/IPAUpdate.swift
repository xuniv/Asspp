import Foundation

enum IPAUpdateError: LocalizedError {
    case invalidPairing, pairingStorage, installationChanged, vpnUnavailable, connection, lookup, notInstalled, notNewer, staging, rejected, unconfirmed

    var errorDescription: String? {
        switch self {
        case .invalidPairing: String(localized: "Choose a valid remote pairing file for this device.")
        case .pairingStorage: String(localized: "Could not save or remove the pairing file. Unlock this device and check available storage.")
        case .installationChanged: String(localized: "The installed app changed during transfer. Check its version and try again.")
        case .vpnUnavailable: String(localized: "Connect LocalDevVPN with its default settings, then try again.")
        case .connection: String(localized: "Could not reach the paired device. Check LocalDevVPN and import a fresh pairing file for this device.")
        case .lookup: String(localized: "Could not check the installed version. Reconnect LocalDevVPN and try again.")
        case .notInstalled: String(localized: "This app is not installed. Choose Install via iDevice or Install via OTA to install it.")
        case .notNewer: String(localized: "The installed app is already at this version or newer. Choose a newer IPA.")
        case .staging: String(localized: "Could not transfer the IPA. Check free space and keep LocalDevVPN connected.")
        case .rejected: String(localized: "iOS did not complete the installation. Check the signature, original App Store license and device compatibility.")
        case .unconfirmed: String(localized: "The IPA was submitted, but the installed build could not be confirmed. Check the app before retrying.")
        }
    }
}

/// One app, selected by its validated main bundle ID. Never remove an existing app.
protocol IPAUpdateDevice: AnyObject {
    func installed(_ bundleID: String) throws -> IPAUpdate.Version?
    func open(_ path: String) throws
    func write(_ data: Data) throws
    func close() throws
    func submit(_ action: IPAUpdate.Action, path: String, bundleID: String) throws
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

    enum Intent: Sendable { case updateOnly, installOrUpdate }
    enum Action: Sendable { case install, upgrade }

    enum Stage: Sendable, Equatable {
        case connecting, checking, transferring(Int), installing, upgrading, verifying, completed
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

    // Use the same connection for the upload and installation. Read a fresh
    // installation record afterwards, even when the service reports success.
    static func run(file: URL, metadata: InstallationProtocol.ImportedMetadata, device: IPAUpdateDevice,
                    intent: Intent = .updateOnly, progress: (Stage) -> Void) throws {
        let target = Version(version: metadata.version, build: metadata.build)
        let bundleID = metadata.bundleID
        progress(.checking)
        try Task.checkCancellation()
        let action: Action
        if let current = try device.installed(bundleID) {
            guard target.isNewer(than: current) else { throw IPAUpdateError.notNewer }
            action = .upgrade
        } else {
            guard intent == .installOrUpdate else { throw IPAUpdateError.notInstalled }
            action = .install
        }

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
        // Never change the selected action if another install races the transfer.
        let latest = try device.installed(bundleID)
        switch action {
        case .install:
            guard latest == nil else { throw IPAUpdateError.installationChanged }
        case .upgrade:
            guard let latest else { throw IPAUpdateError.notInstalled }
            guard target.isNewer(than: latest) else { throw IPAUpdateError.notNewer }
        }
        try Task.checkCancellation()
        progress(action == .install ? .installing : .upgrading)
        try device.submit(action, path: path, bundleID: bundleID)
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
