#if os(iOS)
    import Darwin
    import Foundation
    import IDevice

    /// One short-lived, local RSD connection. All handles stay on the same worker.
    final class PairedUpdateDevice: IPAUpdateDevice {
        private var adapter: OpaquePointer?
        private var handshake: OpaquePointer?
        private var afc: OpaquePointer?
        private var output: OpaquePointer?

        private static func check(_ error: UnsafeMutablePointer<IdeviceFfiError>?, _ failure: IPAUpdateError) throws {
            guard let error else { return }
            // The native error text may contain device or account information.
            idevice_error_free(error)
            throw failure
        }

        private static func parse(_ data: Data) throws -> OpaquePointer {
            var record: OpaquePointer?
            let error = data.withUnsafeBytes { buffer in
                rp_pairing_file_from_bytes(buffer.bindMemory(to: UInt8.self).baseAddress, UInt(buffer.count), &record)
            }
            try check(error, .invalidPairing)
            guard let record else { throw IPAUpdateError.invalidPairing }
            return record
        }

        static func validatePairing(_ data: Data) throws {
            rp_pairing_file_free(try parse(data))
        }

        // Do not contact a LAN host at the same private address when the loopback VPN is off.
        static func hasLocalTunnel() -> Bool {
            var interfaces: UnsafeMutablePointer<ifaddrs>?
            guard getifaddrs(&interfaces) == 0, let head = interfaces else { return false }
            defer { freeifaddrs(head) }
            var current = interfaces
            while let entry = current?.pointee {
                current = entry.ifa_next
                guard let address = entry.ifa_addr, address.pointee.sa_family == AF_INET,
                      String(cString: entry.ifa_name).hasPrefix("utun") else { continue }
                let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
                // LocalDevVPN changed its interface address while retaining the same peer.
                if ip == inet_addr("10.7.1.1") || ip == inet_addr("10.7.0.0") || ip == inet_addr("10.7.0.2") { return true }
            }
            return false
        }

        init(pairing: Data) throws {
            guard Self.hasLocalTunnel() else { throw IPAUpdateError.vpnUnavailable }
            let record = try Self.parse(pairing)
            defer { rp_pairing_file_free(record) }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = UInt16(49152).bigEndian
            address.sin_addr.s_addr = inet_addr("10.7.0.1")
            let error = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: idevice_sockaddr.self, capacity: 1) {
                    tunnel_create_rppairing($0, socklen_t(MemoryLayout<sockaddr_in>.size), "Asspp",
                                            record, nil, nil, &adapter, &handshake)
                }
            }
            try Self.check(error, .connection)
            guard adapter != nil, handshake != nil else { throw IPAUpdateError.connection }
        }

        deinit {
            if output != nil { try? close() }
            afc_client_free(afc)
            rsd_handshake_free(handshake)
            adapter_free(adapter)
        }

        private func proxy() throws -> OpaquePointer {
            var client: OpaquePointer?
            try Self.check(installation_proxy_connect_rsd(adapter, handshake, &client), .connection)
            guard let client else { throw IPAUpdateError.connection }
            return client
        }

        func installed(_ bundleID: String) throws -> IPAUpdate.Version? {
            let client = try proxy()
            defer { installation_proxy_client_free(client) }
            var raw: UnsafeMutableRawPointer?
            var count = 0
            let status = bundleID.withCString { key in
                var filter: UnsafePointer<CChar>? = key
                return installation_proxy_get_apps(client, "User", &filter, 1, &raw, &count)
            }
            try Self.check(status, .lookup)
            guard count > 0 else { return nil }
            guard let raw else { throw IPAUpdateError.lookup }
            let items = raw.assumingMemoryBound(to: plist_t?.self)
            defer {
                idevice_plist_array_free(items, UInt(count))
                idevice_outer_slice_free(raw, UInt(count))
            }
            guard count == 1, let item = items.pointee else { throw IPAUpdateError.lookup }
            guard Self.text(item, "CFBundleIdentifier") == bundleID else { throw IPAUpdateError.lookup }
            if let flag = plist_dict_get_item(item, "IsPlaceholder") {
                var placeholder: UInt8 = 0
                plist_get_bool_val(flag, &placeholder)
                if placeholder != 0 { throw IPAUpdateError.pending }
            }
            guard let build = Self.text(item, "CFBundleVersion") else { throw IPAUpdateError.lookup }
            return .init(version: Self.text(item, "CFBundleShortVersionString"), build: build,
                         record: Self.storeRecord(item))
        }

        private static func text(_ item: plist_t, _ key: String) -> String? {
            var length: UInt64 = 0
            guard let field = plist_dict_get_item(item, key), let text = plist_get_string_ptr(field, &length),
                  (1 ... 1024).contains(length) else { return nil }
            return String(bytes: UnsafeRawBufferPointer(start: text, count: Int(length)), encoding: .utf8)
        }

        private static func identifier(_ item: plist_t, _ key: String) -> UInt64? {
            guard let field = plist_dict_get_item(item, key) else { return nil }
            var value: UInt64 = 0
            plist_get_uint_val(field, &value)
            return value > 0 ? value : StorePurchase.number(text(item, key))
        }

        // Both forms occur in installation_proxy replies. Borrow the nodes only
        // while the targeted Lookup result is alive. Never log a raw record.
        private static func storeRecord(_ item: plist_t) -> StorePurchase.Record? {
            guard let field = plist_dict_get_item(item, "iTunesMetadata") else { return nil }
            if plist_get_node_type(field) == PLIST_DICT {
                let info = plist_dict_get_item(field, StorePurchase.infoKey)
                let account = info.flatMap { plist_dict_get_item($0, "accountInfo") }
                return .init(itemID: identifier(field, "itemId"),
                             accountID: account.flatMap { identifier($0, "DSPersonID") } ?? identifier(field, "DSPersonID"),
                             versionID: identifier(field, "softwareVersionExternalIdentifier"),
                             hasDownloadInfo: info.map { plist_get_node_type($0) == PLIST_DICT } ?? false,
                             manifestInstall: plist_dict_get_item(field, "enterpriseInstallURL") != nil)
            }
            var length: UInt64 = 0
            guard let bytes = plist_get_data_ptr(field, &length),
                  length > 0, length <= UInt64(StorePurchase.limit) else { return nil }
            return StorePurchase.Record.read(Data(bytes: bytes, count: Int(length)))
        }

        func connectAFC() throws {
            guard afc == nil else { return }
            try Self.check(afc_client_connect_rsd(adapter, handshake, &afc), .connection)
            guard afc != nil else { throw IPAUpdateError.connection }
        }

        func open(_ path: String) throws {
            try connectAFC()
            var info = AfcFileInfo()
            if let error = afc_get_file_info(afc, "PublicStaging", &info) {
                idevice_error_free(error)
                try Self.check(afc_make_directory(afc, "PublicStaging"), .staging)
            } else {
                defer { afc_file_info_free(&info) }
                guard let kind = info.st_ifmt, String(cString: kind) == "S_IFDIR" else { throw IPAUpdateError.staging }
            }
            try Self.check(afc_file_open(afc, path, AfcWrOnly, &output), .staging)
            guard output != nil else { throw IPAUpdateError.staging }
        }

        func write(_ data: Data) throws {
            try data.withUnsafeBytes { bytes in
                try Self.check(afc_file_write(output, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count), .staging)
            }
        }

        func close() throws {
            guard let handle = output else { throw IPAUpdateError.staging }
            output = nil // afc_file_close consumes the handle on both success and failure.
            try Self.check(afc_file_close(handle), .staging)
        }

        func submit(_ action: IPAUpdate.Action, path: String, bundleID: String, storeMetadata: Data?) throws {
            let client = try proxy()
            defer { installation_proxy_client_free(client) }
            guard let options = plist_new_dict() else { throw IPAUpdateError.rejected }
            defer { plist_free(options) }
            plist_dict_set_item(options, "CFBundleIdentifier", plist_new_string(bundleID))
            if let storeMetadata {
                let value = storeMetadata.withUnsafeBytes { bytes in
                    plist_new_data(bytes.bindMemory(to: CChar.self).baseAddress, UInt64(bytes.count))
                }
                guard let value else { throw IPAUpdateError.rejected }
                plist_dict_set_item(options, "iTunesMetadata", value)
            }
            switch action {
            case .install: try Self.check(installation_proxy_install(client, path, options), .rejected)
            case .upgrade: try Self.check(installation_proxy_upgrade(client, path, options), .rejected)
            }
        }

        func removeStagingFile(_ path: String) {
            if let error = afc_remove_path(afc, path) { idevice_error_free(error) }
        }
    }
#endif
