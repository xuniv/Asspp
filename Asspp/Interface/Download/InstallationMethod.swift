#if os(iOS)
    import SwiftUI
    import UIKit
    import UniformTypeIdentifiers

    enum InstallationMethod: String {
        case ota, iDevice
        static let preferenceKey = "Asspp.InstallationMethod"
    }

    @MainActor
    @Observable
    final class UpdatePairing {
        static let shared = UpdatePairing()
        private(set) var hasFile = PairingFile().exists
        private(set) var loading = false
        private(set) var checking = false
        var running = false
        var busy: Bool { loading || checking || running }

        static let vpnURL = URL(string: "localdevvpn://enable?scheme=asspp-device")!

        func replace(from url: URL) async throws {
            guard !busy else { return }
            loading = true
            defer { loading = false; hasFile = PairingFile().exists }
            try await Task.detached(priority: .userInitiated) {
                try PairingFile().replace(from: url, validate: PairedUpdateDevice.validatePairing)
            }.value
        }

        func forget() throws {
            guard !busy else { return }
            try PairingFile().remove()
            hasFile = false
        }

        static func ensureTunnel() async throws {
            try Task.checkCancellation()
            if PairedUpdateDevice.hasLocalTunnel() { return }
            guard await UIApplication.shared.open(vpnURL) else { throw IPAUpdateError.vpnUnavailable }
            // The URL callback only brings Asspp to the foreground. Always check
            // the actual local tunnel again before attempting a device session.
            for _ in 0 ..< 48 {
                try await Task.sleep(for: .milliseconds(250))
                if UIApplication.shared.applicationState == .active, PairedUpdateDevice.hasLocalTunnel() { return }
            }
            throw IPAUpdateError.vpnUnavailable
        }

        func checkConnection() async throws {
            guard !busy else { throw IPAUpdateError.connection }
            checking = true
            defer { checking = false }
            try await Self.ensureTunnel()
            let (results, sender) = AsyncStream<Result<Void, IPAUpdateError>>.makeStream(bufferingPolicy: .bufferingOldest(1))
            let probe = Task.detached(priority: .userInitiated) {
                do {
                    let device = try PairedUpdateDevice(pairing: PairingFile().load())
                    try Task.checkCancellation()
                    try device.connectAFC()
                    sender.yield(.success(()))
                } catch {
                    sender.yield(.failure((error as? IPAUpdateError) ?? .connection))
                }
                sender.finish()
            }
            let timer = Task {
                try await Task.sleep(for: .seconds(20))
                sender.yield(.failure(.connection))
                sender.finish()
            }
            defer { timer.cancel(); probe.cancel() }
            for await result in results { return try result.get() }
            throw IPAUpdateError.connection
        }
    }

    struct DevicePairingSection: View {
        @Environment(\.openURL) private var openURL
        @State private var pairing = UpdatePairing.shared
        @State private var choosing = false
        @State private var confirming = false
        @State private var error: String?

        var body: some View {
            Section {
                if pairing.loading {
                    ProgressView("Saving Pairing File…")
                } else if pairing.hasFile {
                    Label("Pairing File Saved", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Replace Pairing File", systemImage: "arrow.triangle.2.circlepath") { choosing = true }
                    Button("Forget Pairing File", role: .destructive) { confirming = true }
                } else {
                    Button("Choose Pairing File", systemImage: "doc.badge.plus") { choosing = true }
                    Link("Pairing File Guide", destination: URL(string: "https://github.com/claration/Impactor#pairing-file")!)
                }
                Button("Connect LocalDevVPN", systemImage: "network") {
                    openURL(UpdatePairing.vpnURL) { opened in
                        if !opened { openURL(URL(string: "https://github.com/jkcoxson/LocalDevVPN#download")!) }
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            } header: {
                Text("Device Pairing")
            } footer: {
                Text("Use this device’s remote pairing file and LocalDevVPN with default settings. Asspp saves a private file on this device, excluded from backups. Keep the original safe.")
            }
            .disabled(pairing.busy)
            .confirmationDialog("Remove the saved pairing file from Asspp?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Forget Pairing File", role: .destructive) {
                    do { try pairing.forget(); error = nil }
                    catch { self.error = IPAUpdateError.pairingStorage.localizedDescription }
                }
            }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { result in
                guard case let .success(url) = result else { return }
                error = nil
                Task {
                    do { try await pairing.replace(from: url) }
                    catch { self.error = ((error as? IPAUpdateError) ?? .invalidPairing).localizedDescription }
                }
            }
        }
    }

    struct InstallationMethodPicker: View {
        @AppStorage(InstallationMethod.preferenceKey) private var method = InstallationMethod.ota
        @State private var pairing = UpdatePairing.shared

        var body: some View {
            if #available(iOS 17.4, *) {
                Picker("Installation Method", selection: $method) {
                    Text("OTA").tag(InstallationMethod.ota)
                    Text("iDevice").tag(InstallationMethod.iDevice)
                }
                .pickerStyle(.segmented)
                .disabled(pairing.busy)
            }
        }
    }

    struct InstallationMethodButton: View {
        @AppStorage(InstallationMethod.preferenceKey) private var method = InstallationMethod.ota
        @State private var pairing = UpdatePairing.shared
        @State private var settings = false
        @State private var error: String?

        var body: some View {
            Button {
                if method == .iDevice {
                    method = .ota
                } else if !pairing.hasFile {
                    method = .iDevice
                    settings = true
                } else {
                    Task {
                        do {
                            try await pairing.checkConnection()
                            method = .iDevice
                        } catch {
                            self.error = ((error as? IPAUpdateError) ?? .connection).localizedDescription
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    if pairing.checking {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: method == .ota ? "server.rack" : "iphone")
                    }
                    Text(verbatim: method == .ota ? "OTA" : "iDevice").font(.subheadline.weight(.semibold))
                }
            }
            .disabled(pairing.busy)
            .accessibilityLabel("Installation Method")
            .accessibilityValue(Text(verbatim: method == .ota ? "OTA" : "iDevice"))
            .accessibilityHint(method == .ota ? Text("Switch to iDevice") : Text("Switch to OTA"))
            .alert("Device Pairing", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("Installation Settings") { method = .iDevice; settings = true }
                Button("Cancel", role: .cancel) {}
            } message: { Text(error ?? "") }
            .sheet(isPresented: $settings) {
                NavigationStack {
                    InstallationSettingsView()
                        .toolbar { Button("Done") { settings = false }.disabled(pairing.loading) }
                }.interactiveDismissDisabled(pairing.loading)
            }
        }
    }

    /// Shared by downloaded and imported IPA detail screens.
    struct IPAInstallActions: View {
        let package: AppStore.AppPackage
        let file: URL
        var country: String?
        @AppStorage(InstallationMethod.preferenceKey) private var method = InstallationMethod.ota
        @State private var installer: Installer?
        @State private var preparing = false
        @State private var error: String?

        var body: some View {
            if package.entityType != .appleTV {
                InstallationMethodPicker().disabled(preparing)
            }
            if #available(iOS 17.4, *), method == .iDevice, package.entityType != .appleTV {
                IPAUpdateButton(package: package, file: file, country: country, intent: .installOrUpdate)
            } else {
                Button("Install via OTA", systemImage: "server.rack") {
                    preparing = true
                    error = nil
                    Task {
                        defer { preparing = false }
                        do { installer = try await Installer(archive: package, path: file) }
                        catch { self.error = error.localizedDescription }
                    }
                }
                .disabled(preparing)
                .sheet(item: $installer) { installer?.destroy(); installer = nil } content: {
                    InstallerView(installer: $0)
                }
                if preparing { ProgressView() }
                if let error { Text(error).foregroundStyle(.red) }
                if package.entityType != .appleTV {
                    IPAUpdateButton(package: package, file: file, country: country)
                }
            }
        }
    }
#endif
