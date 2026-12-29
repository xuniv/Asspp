import CoreFoundation
import Foundation

/// Purchase data belongs to a single completed download. Never use a current
/// login, an imported archive, or a lookup by bundle ID alone as its source.
struct StorePurchase: Sendable {
    static let infoKey = "com.apple.iTunesStore.downloadInfo"
    static let limit = 4 * 1024 * 1024

    struct Source: Sendable {
        let metadata: Data
        let bundleID: String
        let itemID: Int64
        let email: String
        let appleID: String
        let dsid: String
        let storefront: String
        let downloaded: Date
        var externalVersionID: String?
    }

    let data: Data
    let itemID: UInt64
    let accountID: UInt64
    let versionID: UInt64?

    static func number(_ value: Any?) -> UInt64? {
        let text: String
        if let string = value as? String {
            text = string
        } else if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            text = number.stringValue
        } else {
            return nil
        }
        guard let id = UInt64(text), id > 0 else { return nil }
        return id
    }

    static func dictionary(_ data: Data) -> [String: Any]? {
        guard (1 ... limit).contains(data.count) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// Build the binary installation_proxy option in memory. Only scalar Store
    /// fields are copied, never an account object, cookie, token or download URL.
    static func prepare(_ source: Source?, for ipa: InstallationProtocol.ImportedMetadata) throws -> StorePurchase? {
        guard let source, !source.metadata.isEmpty else { return nil }
        guard let original = dictionary(source.metadata), source.bundleID == ipa.bundleID,
              source.itemID > 0, original["enterpriseInstallURL"] == nil else { throw IPAUpdateError.purchaseMismatch }
        let itemID = UInt64(source.itemID)
        let bundle = original["softwareVersionBundleId"] as? String
        guard bundle == ipa.bundleID || number(original["itemId"]) == itemID,
              bundle == nil || bundle == ipa.bundleID,
              original["itemId"] == nil || number(original["itemId"]) == itemID,
              let dsid = number(source.dsid) else { throw IPAUpdateError.purchaseMismatch }

        if let requested = number(source.externalVersionID),
           let returned = number(original["softwareVersionExternalIdentifier"]), requested != returned {
            throw IPAUpdateError.purchaseMismatch
        }
        let previous = original[infoKey] as? [String: Any]
        let account = previous?["accountInfo"] as? [String: Any] ?? [:]
        if let store = account["AccountStoreFront"] as? String, !store.isEmpty,
           !source.storefront.isEmpty, store.split(separator: "-").first != source.storefront.split(separator: "-").first {
            throw IPAUpdateError.purchaseMismatch
        }
        let email = source.email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty, email.utf8.count <= 512 else { throw IPAUpdateError.purchaseMismatch }
        let identities = [email.lowercased(), source.appleID.lowercased()]
        for (fields, names, ids) in [
            (original, ["apple-id", "appleId", "userName"], ["DSPersonID", "downloader-id", "purchaser-id"]),
            (account, ["AppleID", "UserName"], ["DSPersonID", "DownloaderID", "PurchaserID"]),
        ] {
            for key in names {
                if let value = fields[key] as? String, !value.isEmpty, !identities.contains(value.lowercased()) {
                    throw IPAUpdateError.purchaseMismatch
                }
            }
            for key in ids where fields[key] != nil {
                guard number(fields[key]) == dsid else { throw IPAUpdateError.purchaseMismatch }
            }
        }

        var record: [String: Any] = [:]
        for key in ["itemName", "artistId", "artistName", "sellerName", "genre", "genreId", "kind",
                    "bundleShortVersionString", "bundleVersion", "bundleDisplayName", "softwareVersionExternalIdentifier",
                    "releaseDate", "copyright", "product-type", "StoreFront", "storefront"] {
            let value = original[key]
            if value is String || value is NSNumber || value is Date { record[key] = value }
        }
        let id = NSNumber(value: dsid)
        var info: [String: Any] = [
            "AppleID": email, "UserName": email, "DSPersonID": id, "DownloaderID": id,
            "PurchaserID": id, "FamilyID": NSNumber(value: number(account["FamilyID"]) ?? 0),
        ]
        if let store = account["AccountStoreFront"] as? String, !store.isEmpty {
            info["AccountStoreFront"] = store
        } else if !source.storefront.isEmpty {
            info["AccountStoreFront"] = source.storefront
        }
        let formatter = ISO8601DateFormatter()
        let timestamp = previous?["purchaseDate"] as? String ?? original["purchaseDate"] as? String
        // Older downloads may only have the local time of the Store request.
        let date = original["purchaseDate"] as? Date ?? timestamp.flatMap { formatter.date(from: $0) } ?? source.downloaded
        record[infoKey] = ["accountInfo": info, "purchaseDate": formatter.string(from: date)]
        record["purchaseDate"] = date
        record["itemId"] = NSNumber(value: itemID)
        record["softwareVersionBundleId"] = ipa.bundleID
        for key in ["apple-id", "appleId", "userName"] { record[key] = email }
        for key in ["DSPersonID", "downloader-id", "purchaser-id"] { record[key] = id }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: record, format: .binary, options: 0),
              data.count <= limit else { throw IPAUpdateError.purchaseMismatch }
        return StorePurchase(data: data, itemID: itemID, accountID: dsid,
                             versionID: number(record["softwareVersionExternalIdentifier"]))
    }

    enum Status: Sendable { case unknown, missing, manifest, mismatch, present }

    /// Reduce the installation service response to a few fields before releasing
    /// its buffers. Absence of a readable response is different from an empty one.
    struct Record: Equatable, Sendable {
        let itemID: UInt64?
        let accountID: UInt64?
        let versionID: UInt64?
        let hasDownloadInfo: Bool
        let manifestInstall: Bool

        static func read(_ data: Data) -> Record? {
            guard let fields = dictionary(data) else { return nil }
            let info = fields[infoKey] as? [String: Any]
            let account = info?["accountInfo"] as? [String: Any]
            return Record(itemID: number(fields["itemId"]), accountID: number(account?["DSPersonID"] ?? fields["DSPersonID"]),
                          versionID: number(fields["softwareVersionExternalIdentifier"]),
                          hasDownloadInfo: info != nil, manifestInstall: fields["enterpriseInstallURL"] != nil)
        }

        func status(for purchase: StorePurchase?, sameBuild: Bool) -> Status {
            if let purchase {
                if let itemID, itemID != purchase.itemID { return .mismatch }
                if let accountID, accountID != purchase.accountID { return .mismatch }
                if sameBuild, let versionID, let expected = purchase.versionID, versionID != expected { return .mismatch }
            }
            if manifestInstall { return .manifest }
            return hasDownloadInfo && itemID != nil ? .present : .missing
        }
    }
}
