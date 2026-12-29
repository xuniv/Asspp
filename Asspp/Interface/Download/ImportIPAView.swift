import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
    import AppKit
#endif

struct ImportIPAView: View {
    var embedded = false
    @State private var store = ImportedIPAStore.shared
    @State private var choosing = false
    @State private var importTask: Task<Void, Never>?
    @State private var error: String?
    #if os(macOS)
        @State private var devices = DeviceManager()
    #endif

    var body: some View {
        if embedded {
            content
        } else {
            NavigationStack { content }
        }
    }

    private var content: some View {
        Form {
            Section {
                Button("Choose IPA File") { choosing = true }.disabled(importTask != nil)
                if let importTask {
                    ProgressView("Importing IPA...")
                    Button("Cancel", role: .cancel) { importTask.cancel() }
                }
                if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            } footer: {
                Text("Import an IPA from ipatool or another tool without adding an Apple account. Files are kept temporarily and removed after 24 hours or when Asspp restarts. Total storage is limited to 8 GiB.")
            }
            #if os(macOS)
                Section {
                    Picker("Device", selection: $devices.selectedDeviceID) {
                        Text("Select a Device").tag(String?.none)
                        ForEach(devices.devices) { Text($0.name).tag(Optional($0.id)) }
                    }
                    Button("Refresh Devices") { Task { await devices.loadDevices() } }
                }
            #endif
            ForEach(store.items) { item in
                Section {
                    Text(item.package.software.name).font(.headline)
                    Text(item.package.software.bundleID).font(.caption).textSelection(.enabled)
                    IPADetailRows(metadata: item.metadata)
                    Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                    #if os(iOS)
                        IPAInstallActions(package: item.package, file: item.url)
                        Button("Install via AirDrop") { AirDrop(items: [item.url]) }
                        IPAShareRow(url: item.url)
                    #else
                        Button("Install") {
                            guard let device = devices.selectedDevice else { return }
                            Task {
                                if await devices.install(ipa: item.url, to: device) == false { error = String(localized: "Device installation failed. See Settings > Logs for details.") }
                            }
                        }.disabled(devices.selectedDevice == nil || devices.installingProcess != nil)
                        IPAShareRow(url: item.url)
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                    #endif
                    Button("Delete", role: .destructive) { store.remove(item) }
                }
                UnfairPlaySection(inputURL: item.url, package: item.package)
            }
            Section {
                Text("The original IPA is preserved. Installation requires a valid signature and any required App Store license; importing does not resign or decrypt the app.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Import IPA")
        .fileImporter(isPresented: $choosing, allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data]) { result in
            switch result {
            case let .success(url):
                guard importTask == nil else { return }
                error = nil
                importTask = Task { @MainActor in
                    defer { importTask = nil }
                    do {
                        try await store.add(url)
                    } catch {
                        guard !Task.isCancelled else { return }
                        self.error = error.localizedDescription
                    }
                }
            case let .failure(error): self.error = error.localizedDescription
            }
        }
        .onAppear { store.cleanup() }
        .onDisappear { importTask?.cancel() }
        #if os(macOS)
            .task { await devices.loadDevices() }
        #endif
    }
}

/// Display the contents of this IPA even when the Store lists a newer build.
struct IPADetailRows: View {
    let metadata: InstallationProtocol.ImportedMetadata

    var body: some View {
        if let version = metadata.version { LabeledContent("IPA Version", value: version) }
        if metadata.hasBuild { LabeledContent("IPA Build", value: metadata.build) }
        if let minimum = metadata.minimumOS { LabeledContent("Minimum iOS", value: minimum) }
        if !metadata.deviceFamilies.isEmpty {
            LabeledContent("Device Family", value: metadata.deviceFamilies.joined(separator: ", "))
        }
    }
}
