import Foundation

enum WorkspaceBrowserNavigationFailure {
    static func isCancellation(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled
    }

    static func message(for error: (any Error)?) -> String? {
        guard let error, !isCancellation(error) else { return nil }
        let native = error as NSError
        guard native.domain == NSURLErrorDomain else { return error.localizedDescription }
        switch native.code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
            return "The internet connection is unavailable. Check your connection and try again."
        case NSURLErrorTimedOut:
            return "The website took too long to respond. Try loading it again."
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return "The website could not be found. Check its address."
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid:
            return "The website’s secure connection could not be verified."
        default:
            return "The page could not be loaded. Please try again."
        }
    }
}

enum BrowserConnectionSecurity: Equatable {
    case empty, connecting, secure, notSecure, mixedContent, failed
    var symbol: String {
        switch self {
        case .empty: "magnifyingglass"
        case .connecting: "globe"
        case .secure: "lock.fill"
        case .notSecure: "lock.open"
        case .mixedContent, .failed: "exclamationmark.shield"
        }
    }
    var label: String {
        switch self {
        case .empty: "Search or enter an address"
        case .connecting: "Connecting…"
        case .secure: "Encrypted connection"
        case .notSecure: "Not secure — HTTP connection"
        case .mixedContent: "This page includes insecure content"
        case .failed: "Connection could not be completed"
        }
    }
}

/// The UI receives only known messages and typed metadata, never NSError.userInfo
/// or a localized description supplied by WebKit, a website, or a command payload.
struct BrowserNavigationDiagnostic: Equatable {
    let message: String
    let domain: String?
    let code: Int?

    init(_ error: any Error) {
        if let runtimeError = error as? WorkspaceBrowserRuntimeError {
            switch runtimeError {
            case .invalidURL:
                message = "Use an HTTP or HTTPS URL. The address is invalid or uses an unsupported scheme."
            case .permissionDenied:
                message = "Browser permission for this navigation was not granted."
            case .timeLimit:
                message = "Navigation was blocked by Time & Focus."
            case .evaluationFailed:
                message = "The browser could not read the page after navigation."
            default:
                message = runtimeError.errorDescription ?? "The page could not be loaded."
            }
            domain = nil
            code = nil
            return
        }

        let native = error as NSError
        code = native.code
        switch native.domain {
        case NSURLErrorDomain:
            domain = NSURLErrorDomain
            switch native.code {
            case NSURLErrorBadURL, NSURLErrorUnsupportedURL:
                message = "The address is invalid or uses an unsupported URL scheme."
            case NSURLErrorCannotConnectToHost:
                message = "The browser could not connect to the server."
            case NSURLErrorHTTPTooManyRedirects:
                message = "The server redirected the browser too many times."
            default:
                let cleanError = NSError(domain: NSURLErrorDomain, code: native.code, userInfo: nil)
                message = WorkspaceBrowserNavigationFailure.message(for: cleanError) ?? cleanError.localizedDescription
            }
        case "WebKitErrorDomain", "WKErrorDomain", NSPOSIXErrorDomain, NSCocoaErrorDomain, NSOSStatusErrorDomain:
            domain = native.domain
            message = NSError(domain: native.domain, code: native.code, userInfo: nil).localizedDescription
        default:
            domain = nil
            message = "The browser reported a navigation error."
        }
    }
}
