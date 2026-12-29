import Foundation

#if os(Linux)
    extension String { init(localized value: String) { self = value } }
#endif

@main
struct DownloadProtocolChecks {
    static func checkDownloadReuse() throws {
        func target(
            account: String = "a", country: String? = "KR", platform: String = "iPhone",
            app: Int64 = 123, bundle: String = "example.app",
        ) -> DownloadTarget {
            DownloadTarget(accountID: account, country: country, platform: platform, appID: app, bundleID: bundle)
        }
        precondition(DownloadTarget.storefrontID(" 143466-19,29 ") == "143466")
        precondition(DownloadTarget.storefrontID("143441") == "143441")
        precondition(target(country: "kr", bundle: "Example.App") == target())
        precondition(Set([
            target(), target(account: "b"), target(country: "US"), target(country: nil),
            target(platform: "iPad"), target(platform: "AppleTV"), target(app: 456), target(bundle: "example.other"),
        ]).count == 8)

        func matches(_ version: String, id: String? = nil, requestedID: String? = nil, latest: Bool = false) -> Bool {
            DownloadVersion.matches(
                version: version, externalID: id, requestedVersion: "2.0", requestedID: requestedID, expectingLatest: latest,
            )
        }
        precondition(matches("2.0"))
        precondition(!matches("1.0") && !matches("1.0", latest: true))
        precondition(!matches("3.0") && matches("3.0", latest: true))
        precondition(matches("2.0", id: "123", requestedID: "123"))
        precondition(!matches("2.0", id: "123", requestedID: "124"))
        precondition(!matches("2.0", id: "123") && !matches("2.0", requestedID: "123"))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("package.ipa")
        precondition(DownloadTarget.fileSize(at: folder) == nil && DownloadTarget.fileSize(at: file) == nil)
        try Data().write(to: file)
        precondition(DownloadTarget.fileSize(at: file) == nil)
        try Data([1, 2, 3]).write(to: file)
        precondition(DownloadTarget.fileSize(at: file) == 3)
        try Data([1, 2]).write(to: file, options: .atomic)
        precondition(DownloadTarget.fileSize(at: file) == 2)
        let alias = folder.appendingPathComponent("alias.ipa")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
        precondition(DownloadTarget.fileSize(at: alias) == nil)
        try FileManager.default.removeItem(at: file)
        precondition(DownloadTarget.fileSize(at: file) == nil)

        let ids = DownloadVersion.uniqueIDs(["6", "5", "", "4", " 5 ", "3", "2", "1"])
        precondition(ids == ["6", "5", "4", "3", "2", "1"])
        // An older build was opened manually. A removed build is still cached.
        precondition(DownloadVersion.nextIDs(ids, loaded: ["6", "5", "4", "2", "0"], count: 3) == ["3", "1"])
        precondition(DownloadVersion.nextIDs(ids, loaded: [], count: 2) == ["6", "5"])
        precondition(DownloadVersion.nextIDs(ids, loaded: Set(ids), count: 2).isEmpty)
    }

    static func main() async throws {
        try checkDownloadReuse()
        try checkIPADocuments()
        try checkDecryptedExport()

        for (older, newer) in [("1.9", "1.10"), ("1.2.2.99", "1.2.2.113"), ("2.0", "10.0"), ("0.9.7", "0.10"), ("1.0.1", "1.0.1000000000000000000000000")] {
            precondition(DownloadVersion.compare(older, newer) == .orderedAscending)
            precondition(DownloadVersion.compare(newer, older) == .orderedDescending)
        }
        precondition(DownloadVersion.compare("01.0.0", "1") == .orderedSame)

        let empty: [String: Any] = ["songList": [], "status": 0, "jingleDocType": "purchaseSuccess"]
        let success: [String: Any] = ["songList": [["metadata": ["softwareVersionBundleId": "example.app"]]]]
        var requests: [(StoreDownloadProtocol.Endpoint, String?)] = []
        var lookups = 0
        let result = try await StoreDownloadProtocol.fetchWithFallback(version: nil) { endpoint, version in
            requests.append((endpoint, version))
            return endpoint == .volumeStore ? empty : success
        } resolveVersion: {
            lookups += 1
            return "890598805"
        } onFallback: { precondition($0 == "empty-songList") }
        precondition(requests.count == 2 && requests[0].0 == .volumeStore && requests[0].1 == nil)
        precondition(requests[1].0 == .redownload && requests[1].1 == "890598805" && lookups == 1)
        _ = try StoreDownloadProtocol.packageItem(result, bundleID: "example.app")

        // Preserve historical IDs on both endpoints; numeric 5002 is retryable.
        requests = []
        _ = try await StoreDownloadProtocol.fetchWithFallback(version: "12345") { endpoint, version in
            requests.append((endpoint, version))
            return endpoint == .volumeStore ? ["failureType": 5002] : success
        } resolveVersion: { fatalError("Replaced the requested historical version") }
            onFallback: { precondition($0 == "failure-5002") }
        precondition(requests.count == 2 && requests.allSatisfy { $0.1 == "12345" })

        // An empty HTTP 500 from redownload gets one update request with the same version.
        requests = []
        _ = try await StoreDownloadProtocol.fetchWithFallback(version: "12345") { endpoint, version in
            requests.append((endpoint, version))
            switch endpoint {
            case .volumeStore: return empty
            case .redownload: throw StoreDownloadError.emptyResponse(500)
            case .update: return success
            }
        } resolveVersion: { fatalError("Replaced the requested historical version") } onFallback: { _ in }
        precondition(requests.map(\.0) == [.volumeStore, .redownload, .update])
        precondition(requests.allSatisfy { $0.1 == "12345" })

        // Other failures do not qualify, and a failed update never loops.
        for failure in [StoreDownloadError.response(500), .emptyResponse(503), .emptyResponse(500)] {
            requests = []
            do {
                _ = try await StoreDownloadProtocol.fetchWithFallback(version: "12345") { endpoint, version in
                    requests.append((endpoint, version))
                    if endpoint == .volumeStore {
                        return empty
                    }
                    throw failure
                } resolveVersion: { fatalError("Unexpected lookup") } onFallback: { _ in }
                fatalError("Ignored a failed download response")
            } catch {
                if case StoreDownloadError.emptyResponse(500) = failure {
                    precondition(requests.count == 3 && requests.last?.0 == .update)
                } else {
                    precondition(requests.count == 2)
                }
            }
        }

        // A catalog failure never issues an unpinned fallback request.
        requests = []
        do {
            _ = try await StoreDownloadProtocol.fetchWithFallback(version: nil) { endpoint, version in
                requests.append((endpoint, version))
                return empty
            } resolveVersion: { throw StoreDownloadError.catalogUnavailable } onFallback: { _ in }
            fatalError("Ignored catalog failure")
        } catch StoreDownloadError.catalogUnavailable {}
        precondition(requests.count == 1)

        // Successful, rejected and malformed primary responses are not retried.
        for response in [success, ["failureType": "9610"], ["failureType": 2034],
                         ["metrics": ["messageCode": 2042]], ["customerMessage": "Unavailable"],
                         ["songList": [], "dialog": ["kind": "authorization"]],
                         ["action": ["url": "https://example.invalid/termsPage"]],
                         ["status": -1], ["songList": "malformed"]]
        {
            requests = []
            _ = try await StoreDownloadProtocol.fetchWithFallback(version: nil) { endpoint, version in
                requests.append((endpoint, version))
                return response
            } resolveVersion: { fatalError("Unexpected catalog request") }
                onFallback: { _ in fatalError("Unexpected fallback") }
            precondition(requests.count == 1)
        }

        // Even when both endpoints are empty, there is no retry loop.
        requests = []
        let stillEmpty = try await StoreDownloadProtocol.fetchWithFallback(version: "123") { endpoint, version in
            requests.append((endpoint, version))
            return empty
        } resolveVersion: { fatalError("Unexpected lookup") } onFallback: { _ in }
        precondition(requests.count == 2)
        do {
            _ = try StoreDownloadProtocol.packageItem(stillEmpty, bundleID: "example.app")
            fatalError("Accepted an empty package list")
        } catch StoreDownloadError.empty {}
        do {
            _ = try StoreDownloadProtocol.packageItem(success, bundleID: "other.app")
            fatalError("Accepted another app's package")
        } catch StoreDownloadError.invalidPackage {}
        do {
            _ = try StoreDownloadProtocol.packageItem(["failureType": 9610, "customerMessage": "License required"], bundleID: "example.app")
            fatalError("Lost numeric failure code")
        } catch StoreDownloadError.rejected("9610", "License required") {}

        for endpoint in [StoreDownloadProtocol.Endpoint.volumeStore, .redownload, .update] {
            let data = try PropertyListSerialization.data(fromPropertyList: StoreDownloadProtocol.payload(endpoint: endpoint, appID: 123,
                                                                                                          guid: "synthetic", version: "456"), format: .xml, options: 0)
            let payload = StoreProtocol.plist(data)!
            precondition(payload[endpoint.versionKey] as? String == "456")
            precondition(payload[endpoint == .volumeStore ? "appExtVrsId" : "externalVersionId"] == nil)
            precondition(payload["salableAdamId"] as? Int64 == 123)
        }

        let primary = "https://p25-buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/volumeStoreDownloadProduct"
        for url in [primary, "https://downloaddispatch.itunes.apple.com/r/redownload?guid=fixture",
                    "https://downloaddispatch.itunes.apple.com/up/updateProduct?guid=fixture",
                    "https://p71-buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/redownloadProduct"]
        {
            _ = try StoreDownloadProtocol.validatedURL(URL(string: url)!)
        }
        for url in [primary.replacingOccurrences(of: "https:", with: "http:"),
                    primary.replacingOccurrences(of: "p25-buy.itunes.apple.com", with: "p25-buy.itunes.apple.com.attacker.invalid"),
                    primary.replacingOccurrences(of: "p25-buy.", with: "user:password@p25-buy."),
                    primary.replacingOccurrences(of: "/wa/volumeStoreDownloadProduct", with: "/wa/buyProduct"),
                    primary + "#fragment", primary.replacingOccurrences(of: ".com/", with: ".com:8080/")]
        {
            do {
                _ = try StoreDownloadProtocol.validatedURL(URL(string: url)!)
                fatalError("Accepted a credential redirect outside the download endpoints")
            } catch StoreDownloadError.invalidRedirect {}
        }

        // Unknown fields and sensitive values must never reach diagnostic logs.
        let secret = "SECRET-user@example.invalid-cookie-token-url"
        let summary = StoreDownloadProtocol.summary([
            "songList": [["URL": secret, "sinfs": [secret]]], "failureType": secret,
            "customerMessage": secret, "passwordToken": secret, "dialog": ["message": secret],
            "status": secret, secret: secret,
        ])
        precondition(!summary.contains(secret) && summary.contains("songList=1") && summary.contains("failure=other"))
        precondition(StoreDownloadProtocol.fallbackReason(["metrics": ["messageCode": 0]]) == "missing-songList")
        // Catalog IDs accept both current offer shapes, never another app's entry.
        func catalog(_ offers: [[String: Any]], id: String = "123") throws -> Data {
            try JSONSerialization.data(withJSONObject: ["results": [id: ["bundleId": "example.app", "offers": offers]]])
        }
        for offers in [[["version": ["externalId": 456]]],
                       [["version": ["externalId": "456"]]],
                       [["buyParams": "price=0&appExtVrsId=456"]],
                       [["version": ["externalId": "invalid"]], ["buyParams": "appExtVrsId=456"]]]
        {
            let version = try StoreDownloadProtocol.catalogVersion(catalog(offers), appID: 123)
            precondition(version.externalVersionID == "456" && version.bundleID == "example.app")
        }
        for data in try [catalog([]), catalog([["buyParams": "appExtVrsId=secret%20value"]]),
                         catalog([["version": ["externalId": 456]]], id: "999")]
        {
            do {
                _ = try StoreDownloadProtocol.catalogVersion(data, appID: 123)
                fatalError("Accepted missing or invalid catalog data")
            } catch StoreDownloadError.catalogUnavailable {}
        }
        do {
            _ = try StoreDownloadProtocol.packageItem(["songList": "invalid"], bundleID: "example.app")
            fatalError("Misclassified a malformed song list")
        } catch StoreDownloadError.invalidPackage {}
        do {
            _ = try StoreDownloadProtocol.packageItem(["songList": [["metadata": [
                "softwareVersionBundleId": "example.app", "softwareVersionExternalIdentifier": 456,
            ]]]], bundleID: "example.app", version: "123")
            fatalError("Accepted a different historical version")
        } catch StoreDownloadError.invalidPackage {}

        // Ignore extension/Watch metadata; validate the main IPA's actual platform.
        precondition(StoreDownloadProtocol.isMainInfoPlist("Payload/Example.app/Info.plist"))
        for path in ["Payload/Example.app/Watch/Watch.app/Info.plist", "Payload/Example.app/PlugIns/Widget.appex/Info.plist",
                     "Payload/../Info.plist", "Payload//Example.app/Info.plist", "Info.plist"]
        {
            precondition(!StoreDownloadProtocol.isMainInfoPlist(path))
        }
        for info in [
            ["CFBundleIdentifier": "example.app", "CFBundleSupportedPlatforms": ["iPhoneOS"]],
            ["CFBundleIdentifier": "example.app", "DTPlatformName": "iphoneos"],
            ["CFBundleIdentifier": "example.app"],
        ] as [[String: Any]] {
            try StoreDownloadProtocol.validatePackageInfo(info, bundleID: "example.app", platform: "iPhoneOS")
        }
        for info in [
            ["CFBundleIdentifier": "other.app", "CFBundleSupportedPlatforms": ["iPhoneOS"]],
            ["CFBundleIdentifier": "example.app", "CFBundleSupportedPlatforms": ["AppleTVOS"]],
            ["CFBundleIdentifier": "example.app", "CFBundleSupportedPlatforms": []],
            ["CFBundleIdentifier": "example.app", "DTPlatformName": "appletvos"],
        ] as [[String: Any]] {
            do {
                try StoreDownloadProtocol.validatePackageInfo(info, bundleID: "example.app", platform: "iPhoneOS")
                fatalError("Accepted mismatched or missing package identity")
            } catch StoreDownloadError.invalidPackage {}
        }
        let error = NSError(domain: secret, code: 403, userInfo: [NSLocalizedDescriptionKey: secret, NSURLErrorKey: secret])
        precondition(!StoreDiagnostics.errorSummary(error).contains(secret))
        print("Download protocol regression checks passed.")
    }

    private static func checkDecryptedExport() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }

        let original = folder.appendingPathComponent("Decrypted.ipa")
        let bytes = Data("synthetic IPA".utf8)
        try bytes.write(to: original)
        let export = try UnfairPlayExport.namedLink(for: original, bundleID: "com.bundle.id", version: "1.2.3", stripped: false)
        let repeatExport = try UnfairPlayExport.namedLink(for: original, bundleID: "com.bundle.id", version: "1.2.3", stripped: false)
        precondition(export.lastPathComponent == "decrypted-com.bundle.id-v1.2.3.ipa" && export == repeatExport)
        let originalAttributes = try manager.attributesOfItem(atPath: original.path)
        let exportAttributes = try manager.attributesOfItem(atPath: export.path)
        let originalNumber = originalAttributes[.systemFileNumber] as? NSNumber
        precondition(originalNumber != nil && originalNumber == exportAttributes[.systemFileNumber] as? NSNumber)
        let exportedBytes = try Data(contentsOf: export)
        precondition(exportedBytes == bytes && manager.fileExists(atPath: original.path))

        let redacted = try UnfairPlayExport.namedLink(for: original, bundleID: "com.bundle.id", version: "1.2/3", stripped: true)
        precondition(redacted.lastPathComponent == "decrypted-redacted-com.bundle.id-v1.2-3.ipa")
        precondition(redacted.deletingLastPathComponent() == export.deletingLastPathComponent())
    }
}
