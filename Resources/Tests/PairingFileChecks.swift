import Foundation

func checkPairingFile(in root: URL) throws {
    let directory = root.appendingPathComponent("Pairing", isDirectory: true)
    let source = root.appendingPathComponent("input.plist")
    let store = PairingFile(directory: directory)
    let original = Data([1, 2, 3])
    precondition(!store.exists)
    try original.write(to: source)
    _ = try source.resourceValues(forKeys: [.fileSizeKey])
    try store.replace(from: source) { precondition($0 == original) }
    try FileManager.default.removeItem(at: source)
    let relaunched = PairingFile(directory: directory)
    let restored = try relaunched.load()
    precondition(relaunched.exists && restored == original)

    func reject(_ url: URL) throws {
        do {
            try relaunched.replace(from: url) { _ in throw IPAUpdateError.invalidPairing }
            fatalError("Accepted invalid pairing data")
        } catch IPAUpdateError.invalidPairing {}
        let retained = try store.load()
        precondition(retained == original)
    }
    try Data([4]).write(to: source)
    try reject(source)
    let link = root.appendingPathComponent("input-link.plist")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
    let empty = root.appendingPathComponent("empty.plist")
    let oversized = root.appendingPathComponent("oversized.plist")
    try Data().write(to: empty)
    try Data(repeating: 1, count: 256 * 1024 + 1).write(to: oversized)
    for file in [link, empty, oversized] {
        do {
            try store.replace(from: file) { _ in fatalError("Read a symlink, empty or oversized file") }
            fatalError("Invalid file replaced a valid pairing")
        } catch IPAUpdateError.invalidPairing {}
    }
    let retained = try store.load()
    precondition(retained == original)
    // Reuse the same picker URL, including any cached resource values.
    try Data([5]).write(to: source, options: .atomic)
    try store.replace(from: source) { precondition($0 == Data([5])) }
    let replaced = try relaunched.load()
    precondition(replaced == Data([5]))
    for size in [256 * 1024, 37, 1] {
        let next = Data(repeating: 7, count: size)
        try next.write(to: source, options: .atomic)
        try store.replace(from: source) { precondition($0 == next) }
        let snapshot = try relaunched.load()
        precondition(snapshot == next)
    }
    try relaunched.remove()
    try relaunched.remove()
    precondition(!store.exists && FileManager.default.fileExists(atPath: source.path))
    print("Pairing file persistence, invalid input, replacement and removal checks passed.")
}
