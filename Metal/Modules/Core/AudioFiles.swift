import Foundation

package enum LocalAudioFiles {
    package static let extensions = ["mp3", "m4a", "wav", "aac", "flac", "ogg", "wma", "aiff", "alac"]

    package static func urls(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { extensions.contains($0.pathExtension.lowercased()) }
    }

    package struct Signature: Equatable {
        package let size: Int
        package let modified: Date
    }

    package static func signature(for url: URL) -> (fileSize: Int, modificationDate: TimeInterval) {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return (
            values?.fileSize ?? -1,
            values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        )
    }

    package static func signatures(_ urls: [URL]) -> [String: Signature] {
        Dictionary(urls.compactMap { url -> (String, Signature)? in
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize, let modified = values.contentModificationDate else { return nil }
            return (url.lastPathComponent, Signature(size: size, modified: modified))
        }, uniquingKeysWith: { first, _ in first })
    }

    @discardableResult
    package static func copy(_ source: URL, into directory: URL) throws -> URL {
        let files = FileManager.default
        guard extensions.contains(source.pathExtension.lowercased()),
              try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        var destination = directory.appendingPathComponent(source.lastPathComponent)
        if source.standardizedFileURL == destination.standardizedFileURL { return destination }
        let stem = source.deletingPathExtension().lastPathComponent
        let suffix = source.pathExtension
        var copyNumber = 2
        while files.fileExists(atPath: destination.path) {
            if files.contentsEqual(atPath: source.path, andPath: destination.path) { return destination }
            destination = directory.appendingPathComponent("\(stem) (\(copyNumber))").appendingPathExtension(suffix)
            copyNumber += 1
        }
        let staging = directory.appendingPathComponent(".import-" + UUID().uuidString)
        defer { try? files.removeItem(at: staging) }
        try files.copyItem(at: source, to: staging)
        try files.setAttributes([.modificationDate: Date()], ofItemAtPath: staging.path)
        try files.moveItem(at: staging, to: destination)
        return destination
    }
}
