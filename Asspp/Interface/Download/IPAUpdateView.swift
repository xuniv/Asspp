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
        @State private var operation: Task<Void, Error>?
        @State private var cancelling = false

        var body: some View {
            Form {
                Section {
                    Text(package.software.name).font(.headline)
                    Text(package.software.bundleID).font(.caption).textSelection(.enabled)
                    LabeledContent("IPA Version", value: package.software.version)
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
                            Button { install() } label: {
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
            .onChange(of: pairing.loading) { _, _ in error = nil }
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
                if intent == .installOrUpdate {
                    Label("Installation Verified", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Label("Update Verified", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
        }

        private func install() {
            guard !pairing.busy, pairing.hasFile else { return }
            pairing.running = true
            error = nil
            cancelling = false
            stage = .connecting
            let id = package.software.bundleID
            let (events, sender) = AsyncStream<IPAUpdate.Stage>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let work = Task.detached(priority: .userInitiated) { [file, intent] in
                defer { sender.finish() }
                let metadata = try StorePackageValidator.installMetadata(at: file, bundleID: id, requireBuild: true)
                try Task.checkCancellation()
                let record = try PairingFile().load()
                try await UpdatePairing.ensureTunnel()
                try Task.checkCancellation()
                let device = try PairedUpdateDevice(pairing: record)
                try IPAUpdate.run(file: file, metadata: metadata, device: device, intent: intent) { sender.yield($0) }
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
