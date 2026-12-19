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

        static func readPairing(_ file: URL) throws -> Data {
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            let limit = 256 * 1024
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let length = values.fileSize, (1 ... limit).contains(length) else { throw IPAUpdateError.invalidPairing }
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            guard let bytes = try input.read(upToCount: limit + 1), bytes.count == length else { throw IPAUpdateError.invalidPairing }
            rp_pairing_file_free(try parse(bytes))
            return bytes
        }

        // Do not contact a LAN host at the same private address when the loopback VPN is off.
        private static func hasLocalTunnel() -> Bool {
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
            func value(_ key: String) -> String? {
                var length: UInt64 = 0
                guard let field = plist_dict_get_item(item, key), let text = plist_get_string_ptr(field, &length),
                      (1 ... 1024).contains(length) else { return nil }
                return String(bytes: UnsafeRawBufferPointer(start: text, count: Int(length)), encoding: .utf8)
            }
            guard value("CFBundleIdentifier") == bundleID, let build = value("CFBundleVersion") else { throw IPAUpdateError.lookup }
            return .init(version: value("CFBundleShortVersionString"), build: build)
        }

        func open(_ path: String) throws {
            try Self.check(afc_client_connect_rsd(adapter, handshake, &afc), .connection)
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

        func upgrade(_ path: String, bundleID: String) throws {
            let client = try proxy()
            defer { installation_proxy_client_free(client) }
            guard let options = plist_new_dict() else { throw IPAUpdateError.rejected }
            defer { plist_free(options) }
            plist_dict_set_item(options, "CFBundleIdentifier", plist_new_string(bundleID))
            try Self.check(installation_proxy_upgrade(client, path, options), .rejected)
        }

        func removeStagingFile(_ path: String) {
            if let error = afc_remove_path(afc, path) { idevice_error_free(error) }
        }
    }
#endif
