import Foundation

/// A provider log file found on disk, with the stamps used to detect changes.
struct JSONLFile {
    let url: URL
    let size: UInt64
    let mtime: Date

    /// Every `.jsonl` file under `directory`, in stable path order for deterministic deduplication.
    static func discover(in directory: URL) -> [JSONLFile] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var result: [JSONLFile] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "jsonl",
                  let values = try? fileURL.resourceValues(forKeys: keys),
                  values.isRegularFile == true
            else { continue }
            result.append(JSONLFile(
                url: fileURL,
                size: UInt64(values.fileSize ?? 0),
                mtime: values.contentModificationDate ?? .distantPast
            ))
        }
        return result.sorted { $0.url.path < $1.url.path }
    }
}
