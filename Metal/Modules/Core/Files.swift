import Foundation

package enum LocalStateFiles {
    package enum Read<Value> {
        case found(Value)
        case missing
        case unreadable
    }

    private static let writer = DispatchQueue(label: "metal.local-state", qos: .utility)
    private static var protectedFiles = Set<URL>()

    package static func read<Value: Decodable>(_ type: Value.Type, at url: URL) -> Read<Value> {
        writer.sync {
            do {
                let value = try JSONDecoder().decode(type, from: Data(contentsOf: url))
                protectedFiles.remove(url)
                return .found(value)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                protectedFiles.remove(url)
                return .missing
            } catch {
                protectedFiles.insert(url)
                print("Metal local state read failed for \(url.lastPathComponent): \(error)")
                return .unreadable
            }
        }
    }

    package static func save<Value: Encodable>(_ value: Value, at url: URL, excludeFromBackup: Bool = false) {
        writer.async {
            guard !protectedFiles.contains(url) else { return }
            do {
                var options: Data.WritingOptions = .atomic
                #if os(iOS)
                if excludeFromBackup { options.insert(.completeFileProtectionUntilFirstUserAuthentication) }
                #endif
                try JSONEncoder().encode(value).write(to: url, options: options)
                if excludeFromBackup {
                    var target = url
                    var attributes = URLResourceValues()
                    attributes.isExcludedFromBackup = true
                    try target.setResourceValues(attributes)
                }
            } catch {
                print("Metal local state write failed for \(url.lastPathComponent): \(error)")
            }
        }
    }

    package static func whenWritesFinish(_ completion: @escaping () -> Void) {
        writer.async { DispatchQueue.main.async(execute: completion) }
    }
}
