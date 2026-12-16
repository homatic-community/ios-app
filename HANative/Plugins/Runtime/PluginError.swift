import Foundation

/// What a plugin request can fail with. Only `code` crosses into JS (no paths, URLs or server details).
enum PluginError: Error, Equatable, LocalizedError {
    /// Not allowed by the manifest, the card's config or an integration profile.
    case denied(String)
    case failed(String)
    case invalid(String)
    case limit(String)
    case unavailable(String)

    var code: String {
        switch self {
        case .denied: return "EDENIED"
        case .failed: return "EFAILED"
        case .invalid: return "EINVALID"
        case .limit: return "ELIMIT"
        case .unavailable: return "EUNAVAILABLE"
        }
    }

    /// For logs only (never sent to JS).
    var detail: String {
        switch self {
        case .denied(let s), .failed(let s), .invalid(let s), .limit(let s), .unavailable(let s): return s
        }
    }

    var errorDescription: String? { "\(code): \(detail)" }
}
