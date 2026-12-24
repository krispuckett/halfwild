import CryptoKit
import Foundation

/// Photos kept as files in Caches, so one let go from memory comes back from the phone
/// instead of the network. Thread photos keep the bytes the server sent, made into the same
/// image again on the way back; link cards' photos keep their finished picture as a PNG, pixel
/// for pixel. iOS may clear Caches when space runs short; then a photo loads as it did the first
/// time.
struct PhotoDisk: Sendable {
    /// Thread photos, as the server sent them.
    static let threadPhotos = PhotoDisk(name: "ThreadPhotos", limit: 200 * 1_048_576)
    /// Link cards' photos, finished (LinkPhotos).
    static let linkPhotos = PhotoDisk(name: "LinkPhotos", limit: 60 * 1_048_576)

    let folder: URL
    /// The most the folder keeps, in bytes; past it the oldest files go.
    let limit: Int

    init(name: String, limit: Int) {
        folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: name, directoryHint: .isDirectory)
        self.limit = limit
    }

    /// A key as a file name: any path or address, the same name each time.
    private func file(_ key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: digest)
    }

    /// Read off the main actor: a photo is a few megabytes.
    @concurrent
    func data(for key: String) async -> Data? {
        let url = file(key)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        // Touched, so the folder lets the photos read least lately go first.
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: url.path)
        return data
    }

    @concurrent
    func keep(_ data: Data, for key: String) async {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file(key), options: .atomic)
        trim()
    }

    /// Past the limit, the files read least lately go until it's three quarters full.
    private func trim() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return }
        let sized = files.compactMap { url -> (url: URL, size: Int, date: Date)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = sized.reduce(0) { $0 + $1.size }
        guard total > limit else { return }
        for old in sized.sorted(by: { $0.date < $1.date }) where total > limit * 3 / 4 {
            try? FileManager.default.removeItem(at: old.url)
            total -= old.size
        }
    }
}
