import Foundation
import Testing

/// A process-local home prevents the shared icon cache from touching real app caches.
@MainActor
func requireSemanticValidationCacheIsolation() throws {
    guard let privateRoot = ProcessInfo.processInfo.environment["TYPEFLUX_VALIDATION_PRIVATE_ROOT"] else { return }
    let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    try #require(cache.path.hasPrefix(privateRoot + "/"), "Foundation cache isolation failed")
}
