import Foundation
import Observation

@MainActor
@Observable
final class ImportedIPAStore {
    struct Item: Identifiable {
        let id: UUID
        let package: AppStore.AppPackage
        let metadata: InstallationProtocol.ImportedMetadata
        let url: URL
        let size: Int64
        let createdAt: Date
    }

    static let shared = ImportedIPAStore()
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Asspp-Imported-IPAs", isDirectory: true)
    private let maxBytes: Int64 = 8 * 1024 * 1024 * 1024
    private(set) var items: [Item] = []
    private var timer: Timer?

    private init() {
        // Deliberately separate from persistent downloaded packages and accounts.
        try? FileManager.default.removeItem(at: directory)
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.cleanup() }
        }
    }

    func add(_ source: URL) async throws {
        try Task.checkCancellation()
        guard source.isFileURL, source.pathExtension.lowercased() == "ipa" else { throw InstallationError.invalidIPA }
        cleanup()
        let id = UUID()
        let target = directory.appendingPathComponent(id.uuidString).appendingPathExtension("ipa")
        let coordinator = NSFileCoordinator()
        let worker = Task.detached(priority: .userInitiated) { [maxBytes] in
            let size = try Self.copy(source, to: target, coordinator: coordinator, limit: maxBytes)
            try Task.checkCancellation()
            return (try StorePackageValidator.importedPackage(at: target), size)
        }
        do {
            let (validated, size) = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
                coordinator.cancel()
            }
            try Task.checkCancellation()
            // Evict only after the replacement file has passed validation.
            while items.reduce(size, { $0 + $1.size }) > maxBytes, let oldest = items.last { remove(oldest) }
            items.insert(Item(id: id, package: validated.package, metadata: validated.metadata,
                              url: target, size: size, createdAt: Date()), at: 0)
            #if os(iOS)
                SharedIPAs.shared.refresh()
            #endif
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }

    private nonisolated static func copy(_ source: URL, to target: URL, coordinator: NSFileCoordinator, limit: Int64) throws -> Int64 {
        func checkedSize(_ url: URL) throws -> Int64 {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = (attributes[.size] as? NSNumber)?.int64Value, size > 0, size <= limit
            else { throw InstallationError.invalidIPA }
            return size
        }

        try Task.checkCancellation()
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<Int64, Error>?
        // Files may supply a different URL once an iCloud placeholder has been downloaded.
        coordinator.coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { readable in
            result = Result {
                try Task.checkCancellation()
                let expected = try checkedSize(readable)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: readable, to: target)
                try Task.checkCancellation()
                let size = try checkedSize(target)
                guard size == expected else { throw InstallationError.invalidIPA }
                return size
            }
        }
        try Task.checkCancellation()
        if let coordinationError { throw coordinationError }
        guard let result else { throw InstallationError.invalidIPA }
        return try result.get()
    }

    func remove(_ item: Item) {
        try? FileManager.default.removeItem(at: item.url)
        items.removeAll { $0.id == item.id }
        #if os(iOS)
            SharedIPAs.shared.refresh()
        #endif
    }

    func cleanup() {
        let expired = items.filter { $0.createdAt < Date().addingTimeInterval(-24 * 3600) || !FileManager.default.fileExists(atPath: $0.url.path) }
        expired.forEach(remove)
    }
}
