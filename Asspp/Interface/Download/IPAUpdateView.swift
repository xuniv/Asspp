#if os(iOS)
    import SwiftUI

    struct IPAUpdateButton: View {
        let package: AppStore.AppPackage
        let file: URL
        var country: String?
        var intent = IPAUpdate.Intent.updateOnly
        @State private var showing = false

        var body: some View {
            Button { showing = true } label: {
                if intent == .installOrUpdate {
                    Label("Install via iDevice", systemImage: "iphone")
                } else {
                    Label("Update Installed App", systemImage: "arrow.up.circle")
                }
            }
            .sheet(isPresented: $showing) {
                NavigationStack { IPAUpdateView(package: package, file: file, country: country, intent: intent) }
            }
        }
    }

    private struct IPAUpdateView: View {
        let package: AppStore.AppPackage
        let file: URL
        let country: String?
        let intent: IPAUpdate.Intent
        @Environment(\.dismiss) private var dismiss
        @State private var pairing = UpdatePairing.shared
        @State private var error: String?
        @State private var stage: IPAUpdate.Stage?
        @State private var operation: Task<IPAUpdate.Report, Error>?
        @State private var report: IPAUpdate.Report?
        @State private var details: InstallationProtocol.ImportedMetadata?
        @State private var confirmingRestore = false
        @State private var restoring = false
        @State private var cancelling = false

        var body: some View {
            Form {
                Section {
                    Text(package.software.name).font(.headline)
                    Text(package.software.bundleID).font(.caption).textSelection(.enabled)
                    if let details {
                        IPADetailRows(metadata: details)
                    } else {
                        LabeledContent("IPA Version", value: package.software.version)
                    }
                    if let country { LabeledContent("Storefront", value: country) }
                } footer: {
                    if intent == .installOrUpdate {
                        Text("iDevice installs a new app or updates the existing app if this IPA is newer.")
                    } else {
                        Text("If iOS says this bundle ID is already installed, keep the existing app. Choose how to update it below.")
                    }
                }
                if #available(iOS 17.4, *) {
                    DevicePairingSection()
                    Section {
                        if let stage { status(stage) }
                        if let error { Text(error).foregroundStyle(.red) }
                        if let operation {
                            if stage != .installing && stage != .upgrading && stage != .verifying && stage != .completed {
                                Button("Cancel", role: .cancel) {
                                    cancelling = true
                                    operation.cancel()
                                }.disabled(cancelling)
                            }
                        } else if stage != .completed {
                            Button { perform(intent) } label: {
                                if intent == .installOrUpdate {
                                    Label("Install or Update", systemImage: "iphone")
                                } else {
                                    Label("Update with This IPA", systemImage: "arrow.up.circle.fill")
                                }
                            }
                            .disabled(!pairing.hasFile || pairing.busy)
                        }
                    } footer: {
                        Text("Keep Asspp open. iOS checks the original IPA’s signature and license. Asspp never removes or re-signs the installed app.")
                    }
                    storeSection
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
            .navigationTitle(intent == .installOrUpdate ? String(localized: "Install via iDevice") : String(localized: "Update Installed App"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.disabled(operation != nil || pairing.loading) }
            .interactiveDismissDisabled(operation != nil || pairing.loading)
            .task(id: file) {
                let id = package.software.bundleID
                let info = await Task.detached(priority: .utility) { [file] in
                    try? StorePackageValidator.installMetadata(at: file, bundleID: id)
                }.value
                if !Task.isCancelled { details = info }
            }
            .onChange(of: pairing.loading) { _, _ in error = nil; report = nil }
        }

        private var download: PackageManifest? {
            guard package.software.id > 0 else { return nil }
            return Downloads.this.manifests.first {
                $0.package.software.id == package.software.id && $0.package.software.bundleID == package.software.bundleID &&
                    $0.targetLocation == file && $0.completed
            }
        }

        private var purchaseSource: StorePurchase.Source? {
            guard let download, !download.iTunesMetadata.isEmpty else { return nil }
            let account = download.account.account
            return .init(metadata: download.iTunesMetadata, bundleID: download.package.software.bundleID,
                         itemID: download.package.software.id, email: account.email, appleID: account.appleId,
                         dsid: account.directoryServicesIdentifier, storefront: account.store, downloaded: download.creation,
                         externalVersionID: download.package.externalVersionID)
        }

        private var storeSection: some View {
            Section {
                if let report {
                    if let version = report.version { LabeledContent("Installed Version", value: version) }
                    LabeledContent("Installed Build", value: report.build)
                    recordStatus(report.status)
                    if report.canRestore && !restoring {
                        Button("Restore App Store Record") { confirmingRestore = true }
                            .confirmationDialog("Reinstall this exact build?", isPresented: $confirmingRestore, titleVisibility: .visible) {
                                Button("Reinstall with Purchase Record") { perform(.restoreRecord) }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text("Asspp will ask iOS to reinstall this IPA in place with its original purchase information. Back up important data first.")
                            }
                    }
                }
                Button("Check App Store Record") { perform(.checkRecord) }
            } header: {
                Text("App Store Updates")
            } footer: {
                if purchaseSource != nil {
                    Text("iDevice sends this download’s purchase record to iOS. For an existing OTA copy, check its record with the same IPA. Enable App Updates in App Store settings. Apple controls eligibility and may require the original account.")
                } else {
                    Text("This IPA has no matching Asspp purchase record. iOS can only use the information already in the file.")
                }
            }
            .disabled(!pairing.hasFile || pairing.busy)
        }

        @ViewBuilder private func recordStatus(_ value: StorePurchase.Status) -> some View {
            switch value {
            case .present:
                Label("Purchase Record Found", systemImage: "checkmark.circle").foregroundStyle(.green)
            case .manifest:
                Text("iOS reports an OTA installation. App Store updates may be unavailable.")
            case .missing:
                Text("The installed app has no complete App Store purchase record.")
            case .unknown:
                Text("iOS did not return a readable purchase record. App Store recognition could not be verified.")
            case .mismatch:
                Text(IPAUpdateError.recordConflict.localizedDescription).foregroundStyle(.orange)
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
            case .installing: ProgressView("Installing App…")
            case .upgrading: ProgressView("Updating Installed App…")
            case .verifying: ProgressView("Verifying Installed Build…")
            case .completed:
                if restoring {
                    Label("Installed Build Verified", systemImage: "checkmark.circle")
                } else if intent == .installOrUpdate {
                    Label("Installation Verified", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Label("Update Verified", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
        }

        private func perform(_ request: IPAUpdate.Intent) {
            guard !pairing.busy, pairing.hasFile else { return }
            pairing.running = true
            let source = purchaseSource
            report = nil
            restoring = request == .restoreRecord
            error = nil
            cancelling = false
            stage = .connecting
            let id = package.software.bundleID
            let (events, sender) = AsyncStream<IPAUpdate.Stage>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let work = Task.detached(priority: .userInitiated) { [file] in
                defer { sender.finish() }
                let metadata = try StorePackageValidator.installMetadata(at: file, bundleID: id, requireBuild: true)
                try Task.checkCancellation()
                let record = try PairingFile().load()
                try await UpdatePairing.ensureTunnel()
                try Task.checkCancellation()
                let device = try PairedUpdateDevice(pairing: record)
                return try IPAUpdate.run(file: file, metadata: metadata, device: device,
                                         intent: request, source: source) { sender.yield($0) }
            }
            operation = work
            Task {
                defer { operation = nil; pairing.running = false }
                for await event in events { stage = event }
                do {
                    report = try await work.value
                    if request == .checkRecord { stage = nil }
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
