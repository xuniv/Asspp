#if os(iOS)
    import Foundation
    import Observation

    @MainActor
    @Observable
    final class SharedIPAs {
        static let shared = SharedIPAs()
        nonisolated static let storage = IPADocuments(
            documents: .documentsDirectory,
            support: URL.applicationSupportDirectory.appendingPathComponent("Asspp", isDirectory: true),
        )
        private let queue = DispatchQueue(label: "wiki.qaq.Asspp.Files", qos: .utility)
        private var needsRefresh = false
        private var resetting = false
        private(set) var refreshing = false
        private(set) var failed = false

        func refresh() {
            guard !resetting else { return }
            if refreshing {
                needsRefresh = true
                return
            }
            refreshing = true
            // Snapshot after the current store mutation finishes. Collapse bursts
            // of changes into at most one pending pass over the library.
            Task { @MainActor in self.publish() }
        }

        private func publish() {
            guard !resetting else { return }
            needsRefresh = false
            var files = Downloads.this.manifests.filter(\.completed).map {
                IPADocuments.Item(id: $0.id, source: $0.targetLocation, folder: .downloads,
                                  bundleID: $0.package.software.bundleID, version: $0.version)
            }
            files += ImportedIPAStore.shared.items.map {
                IPADocuments.Item(id: $0.id, source: $0.url, folder: .imports,
                                  bundleID: $0.package.software.bundleID, version: $0.package.software.version)
            }
            files += UnfairPlayArtifactStore.shared.items.map { artifact in
                let prefix: String
                switch artifact.operation {
                case .decrypt: prefix = artifact.stripped ? "decrypted-redacted-" : "decrypted-"
                case .stripAccountData: prefix = "redacted-"
                case .convertIPAMacOS: prefix = "macOS-"
                default: prefix = "processed-"
                }
                return IPADocuments.Item(id: artifact.id, source: artifact.url, folder: .processed,
                                         bundleID: artifact.package.software.bundleID, version: artifact.package.software.version,
                                         prefix: prefix)
            }
            queue.async { [files, storage = Self.storage] in
                let success = (try? storage.synchronize(files)) != nil
                Task { @MainActor in
                    if self.needsRefresh {
                        self.publish()
                    } else {
                        self.refreshing = false
                        self.failed = !success
                    }
                }
            }
        }

        func reset() throws {
            resetting = true
            let storage = Self.storage
            try queue.sync { try storage.synchronize([]) }
        }
    }
#endif
