import Foundation

/// An update or a queued download belongs to one storefront and one account.
/// The Downloads list may still group those rows by bundle ID for display.
struct DownloadTarget: Hashable {
    let accountID: String
    let country: String?
    let platform: String
    let appID: Int64
    let bundleID: String

    init(accountID: String, country: String?, platform: String, appID: Int64, bundleID: String) {
        self.accountID = accountID
        self.country = country?.uppercased()
        self.platform = platform
        self.appID = appID
        self.bundleID = bundleID.lowercased()
    }

    static func storefrontID(_ value: String) -> String {
        String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix { $0 != "-" })
    }

    static func fileSize(at url: URL) -> Int64? {
        // URL resource values can stay cached after replacing a file at the
        // same path on Apple platforms, even if the earlier size was zero.
        guard url.isFileURL, let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.int64Value, size > 0 else { return nil }
        return size
    }
}

enum DownloadVersion {
    /// A pinned historical build is never interchangeable with a request for
    /// the current listing, even when both have the same marketing version.
    static func matches(
        version: String, externalID: String?, requestedVersion: String, requestedID: String?, expectingLatest: Bool,
    ) -> Bool {
        if let requestedID { return !requestedID.isEmpty && externalID == requestedID }
        guard externalID == nil, !version.isEmpty, !requestedVersion.isEmpty else { return false }
        return version == requestedVersion || (expectingLatest && compare(version, requestedVersion) == .orderedDescending)
    }

    static func uniqueIDs(_ identifiers: [String]) -> [String] {
        var seen = Set<String>()
        return identifiers.compactMap { raw in
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return !id.isEmpty && seen.insert(id).inserted ? id : nil
        }
    }

    static func nextIDs(_ identifiers: [String], loaded: Set<String>, count: Int) -> [String] {
        Array(identifiers.lazy.filter { !loaded.contains($0) }.prefix(max(0, count)))
    }

    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        func components(_ version: String) -> [Substring]? {
            let parts = version.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48 ... 57).contains($0) } }) else { return nil }
            return parts.map { $0.drop(while: { $0 == "0" }) }
        }

        if let lhs = components(lhs), let rhs = components(rhs) {
            for index in 0 ..< max(lhs.count, rhs.count) {
                let a = index < lhs.count ? lhs[index] : ""
                let b = index < rhs.count ? rhs[index] : ""
                if a.count != b.count { return a.count < b.count ? .orderedAscending : .orderedDescending }
                if a != b { return a < b ? .orderedAscending : .orderedDescending }
            }
            return .orderedSame
        }
        return lhs.compare(rhs, options: [.numeric, .caseInsensitive, .literal], locale: Locale(identifier: "en_US_POSIX"))
    }
}
