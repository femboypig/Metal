import Foundation
import CryptoKit

package struct LyricsHTTPError: Error { var retryAfter: Double; var statusCode: Int? = nil }
package struct LyricsProviderAttempt {
    package var name: String
    package var resultCount: Int
    package var matchCount: Int
    package var failed = false
    package var statusCode: Int?
    package var summary: String {
        if failed {
            if statusCode == 401 && name == "Better Lyrics" { return "Not in public cache" }
            return statusCode == 429 ? "Try again later" : "Unavailable"
        }
        if matchCount > 0 { return "\(matchCount) matching versions" }
        return resultCount > 0 ? "No matching recording" : "No results"
    }
}

package struct LyricsSearchOutcome {
    package var candidates: [LyricsCandidate]
    package var attempts: [LyricsProviderAttempt]
    package var hasFailures: Bool { attempts.contains { $0.failed } }
}
package enum LyricsProviderConfigurationError: Error { case noProviders }
package protocol LyricsProvider { func search(_ query: LyricsQuery) async throws -> [LyricsCandidate] }
