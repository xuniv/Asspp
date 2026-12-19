#if os(iOS)
    import SwiftUI
    import UniformTypeIdentifiers

    struct IPAUpdateButton: View {
        let package: AppStore.AppPackage
        let file: URL
        var country: String?
        @State private var showing = false

        var body: some View {
            Button("Update Installed App", systemImage: "arrow.up.circle") { showing = true }
                .sheet(isPresented: $showing) {
                    NavigationStack { IPAUpdateView(package: package, file: file, country: country) }
                }
        }
    }

    /// Pairing is opt-in and memory-only. Keep it available for the user's next
    /// update, never in a download record, backup, or the web runtime.
    @MainActor
    @Observable
    final class UpdatePairing {
        static let shared = UpdatePairing()
        var record: Data?
        var running = false
    }

    private struct IPAUpdateView: View {
        let package: AppStore.AppPackage
        let file: URL
        let country: String?
        @Environment(\.dismiss) private var dismiss
        @Environment(\.openURL) private var openURL
        @State private var pairing = UpdatePairing.shared
        @State private var choosing = false
        @State private var loading = false
        @State private var error: String?
        @State private var stage: IPAUpdate.Stage?
        @State private var operation: Task<Void, Error>?
        @State private var cancelling = false

        var body: some View {
            Form {
                Section {
                    Text(package.software.name).font(.headline)
                    Text(package.software.bundleID).font(.caption).textSelection(.enabled)
                    LabeledContent("IPA Version", value: package.software.version)
                } footer: {
                    Text("If iOS says this bundle ID is already installed, keep the existing app. Choose how to update it below.")
                }
                if #available(iOS 17.4, *) {
                    Section {
                        if pairing.record == nil {
                            Button("Choose Pairing File", systemImage: "doc.badge.plus") { choosing = true }
                            if loading { ProgressView() }
                            Link("Pairing File Guide", destination: URL(string: "https://github.com/claration/Impactor#pairing-file")!)
                        } else {
                            Button("Forget Pairing File", role: .destructive) {
                                pairing.record = nil
                                error = nil
                            }
                        }
                        Button("Connect LocalDevVPN", systemImage: "network") {
                            openURL(URL(string: "localdevvpn://enable")!) { opened in
                                if !opened { openURL(URL(string: "https://github.com/jkcoxson/LocalDevVPN#download")!) }
                            }
                        }
                    } header: {
                        Text("Device Pairing")
                    } footer: {
                        Text("Use this device’s remote pairing file and LocalDevVPN with default settings. Treat the file like a password. Asspp keeps it in memory until you forget it or the app quits.")
                    }
                    .disabled(pairing.running || loading)
                    Section {
                        if let stage { status(stage) }
                        if let error { Text(error).foregroundStyle(.red) }
                        if let operation {
                            if stage != .upgrading && stage != .verifying && stage != .completed {
                                Button("Cancel", role: .cancel) {
                                    cancelling = true
                                    operation.cancel()
                                }.disabled(cancelling)
                            }
                        } else if stage != .completed {
                            Button("Update with This IPA", systemImage: "arrow.up.circle.fill") { update() }
                                .disabled(pairing.record == nil || pairing.running || loading)
                        }
                    } footer: {
                        Text("Keep Asspp open. iOS checks the original IPA’s signature and license. Asspp never removes or re-signs the installed app.")
                    }
                }
                if let product = IPAUpdate.productURL(id: package.software.id, country: country) {
                    Section {
                        Link("Open in App Store", destination: product)
                    } footer: {
                        Text("For the latest release, tap Update in the App Store if available. This uses the device’s App Store account.")
                    }
                    .disabled(pairing.running)
                }
                Section {
                    IPAShareRow(url: file)
                } footer: {
                    Text("You can also transfer this IPA to a Mac and install it on the connected device with Apple Configurator.")
                }
                .disabled(pairing.running)
            }
            .navigationTitle("Update Installed App")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.disabled(operation != nil || loading) }
            .interactiveDismissDisabled(operation != nil || loading)
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { result in
                guard case let .success(url) = result else { return }
                loading = true
                error = nil
                Task {
                    defer { loading = false }
                    do {
                        pairing.record = try await Task.detached(priority: .userInitiated) {
                            try PairedUpdateDevice.readPairing(url)
                        }.value
                    } catch { self.error = IPAUpdateError.invalidPairing.localizedDescription }
                }
            }
        }

        @ViewBuilder private func status(_ stage: IPAUpdate.Stage) -> some View {
            switch stage {
            case .connecting: ProgressView("Connecting to This Device…")
            case .checking: ProgressView("Checking Installed Version…")
            case let .transferring(percent):
                ProgressView(value: Double(percent), total: 100) {
                    Text("Transferring IPA…")
                } currentValueLabel: {
                    Text(Double(percent) / 100, format: .percent)
                }
            case .upgrading: ProgressView("Updating Installed App…")
            case .verifying: ProgressView("Verifying Installed Build…")
            case .completed:
                Label("Update Verified", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
        }

        private func update() {
            guard !pairing.running, let record = pairing.record else { return }
            pairing.running = true
            error = nil
            cancelling = false
            stage = .connecting
            let id = package.software.bundleID
            let (events, sender) = AsyncStream<IPAUpdate.Stage>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let work = Task.detached(priority: .userInitiated) { [file] in
                defer { sender.finish() }
                let metadata = try StorePackageValidator.installMetadata(at: file, bundleID: id, requireBuild: true)
                try Task.checkCancellation()
                let device = try PairedUpdateDevice(pairing: record)
                try IPAUpdate.run(file: file, metadata: metadata, device: device) { sender.yield($0) }
            }
            operation = work
            Task {
                defer { operation = nil; pairing.running = false }
                for await event in events { stage = event }
                do {
                    try await work.value
                } catch is CancellationError {
                    stage = nil
                } catch {
                    stage = nil
                    if let failure = error as? IPAUpdateError {
                        self.error = failure.localizedDescription
                    } else {
                        self.error = InstallationError.invalidIPA.localizedDescription
                    }
                }
            }
        }
    }
#endif
