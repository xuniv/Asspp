import Foundation

func checkIPADocuments() throws {
    let manager = FileManager.default
    let home = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? manager.removeItem(at: home) }
    let documents = home.appendingPathComponent("Documents", isDirectory: true)
    let support = home.appendingPathComponent("Application Support/Asspp", isDirectory: true)
    let storage = IPADocuments(documents: documents, support: support)
    let legacy = documents.appendingPathComponent("Asspp", isDirectory: true)
    let library = storage.library
    let bytes = Data("synthetic IPA".utf8)
    let config = Data("private test metadata".utf8)
    let original = "Packages/example.app/1.0/test.ipa"
    let metadata = "Config/DownloadRequests"
    try manager.createDirectory(at: legacy.appendingPathComponent("Config"), withIntermediateDirectories: true)
    try manager.createDirectory(at: legacy.appendingPathComponent("Packages/example.app/1.0"), withIntermediateDirectories: true)
    try bytes.write(to: legacy.appendingPathComponent(original))
    try config.write(to: legacy.appendingPathComponent(metadata))
    try storage.prepareLibrary()
    try storage.prepareLibrary()
    let source = library.appendingPathComponent(original)
    let restored = try Data(contentsOf: library.appendingPathComponent(metadata))
    precondition(restored == config && !manager.fileExists(atPath: legacy.path))
    let history = IPADocuments.Item(id: UUID(), source: source, folder: .downloads, bundleID: "example.app", version: "1.0")
    let duplicate = IPADocuments.Item(id: UUID(), source: source, folder: .downloads, bundleID: "example.app", version: "1.0")
    let temporary = IPADocuments.Item(id: UUID(), source: source, folder: .imports, bundleID: "example.app", version: "1.0")
    let processed = IPADocuments.Item(id: UUID(), source: source, folder: .processed, bundleID: "example.app", version: "1.0", prefix: "decrypted-")
    let files = [history, duplicate, temporary, processed]
    try storage.synchronize(files)
    try storage.synchronize(files)
    let expected = ["Downloads/example.app-v1.0.ipa", "Downloads/example.app-v1.0 (2).ipa",
                    "Imports/example.app-v1.0.ipa", "Processed/decrypted-example.app-v1.0.ipa"]
    let shared = try manager.subpathsOfDirectory(atPath: documents.path).filter {
        var directory: ObjCBool = false
        return manager.fileExists(atPath: documents.appendingPathComponent($0).path, isDirectory: &directory) && !directory.boolValue
    }
    precondition(shared.sorted() == expected.sorted())
    for name in expected {
        let data = try Data(contentsOf: documents.appendingPathComponent(name))
        precondition(data == bytes)
    }
    let changed = documents.appendingPathComponent(expected[0])
    try Data("edited by an external app".utf8).write(to: changed)
    let untouched = try Data(contentsOf: source)
    precondition(untouched == bytes)
    try storage.synchronize([history, duplicate, processed])
    precondition(!manager.fileExists(atPath: documents.appendingPathComponent(expected[2]).path))
    let recovered = try Data(contentsOf: documents.appendingPathComponent("Downloads/example.app-v1.0 (3).ipa"))
    precondition(recovered == bytes)
    try storage.synchronize([])
    let remaining = try manager.subpathsOfDirectory(atPath: documents.path).filter { $0.hasSuffix(".ipa") }
    precondition(remaining == [expected[0]] && manager.fileExists(atPath: source.path))

    let imports = documents.appendingPathComponent("Imports")
    try manager.removeItem(at: imports)
    try manager.createSymbolicLink(at: imports, withDestinationURL: support)
    do {
        try storage.synchronize([temporary])
        fatalError("Followed a symbolic link in shared storage")
    } catch is CocoaError {}
    precondition(!manager.fileExists(atPath: support.appendingPathComponent("example.app-v1.0.ipa").path))
    print("Private library migration, Files visibility, copy isolation, collision and cleanup checks passed.")
}
