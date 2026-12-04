import Foundation
import os

/// An unresponsive Core ML call can outlive its deadline. Keep that call
/// isolated and do not enqueue replacement jobs behind it.
package final class Runtime {
    package enum Failure: LocalizedError {
        case timeout, stalled
        package var errorDescription: String? {
            switch self {
            case .timeout: return "Core ML did not return before the analysis deadline"
            case .stalled: return "Core ML worker was unresponsive"
            }
        }
    }

    private final class Response<Value>: @unchecked Sendable {
        let finished = DispatchSemaphore(value: 0)
        var result: Result<Value, Error>?
    }

    private let name: String
    private let queue: DispatchQueue
    private let signposter = OSSignposter(subsystem: "Metal", category: "Intelligence model timing")
    private var stalled = false
    package var isStalled: Bool { stalled }

    package init(_ name: String = "Model") {
        self.name = name
        queue = DispatchQueue(label: "metal.intelligence.coreml." + name, qos: .utility)
    }

    package func run<Value>(timeout: Double = 25, _ operation: @escaping () throws -> Value) throws -> Value {
        guard !stalled else { throw Failure.stalled }
        let response = Response<Value>()
        queue.async { [name, signposter] in
            let interval = signposter.beginInterval("Core ML operation", id: signposter.makeSignpostID(),
                                                     "\(name, privacy: .public)")
            response.result = Result { try autoreleasepool(invoking: operation) }
            signposter.endInterval("Core ML operation", interval)
            response.finished.signal()
        }
        guard response.finished.wait(timeout: .now() + timeout) == .success, let result = response.result else {
            stalled = true
            throw Failure.timeout
        }
        return try result.get()
    }
}
