import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Exact operator-approved public HTTPS pages only. Search results cannot grant fetch access.
enum ProactiveOpportunityPage {
    static func canonicalURL(_ raw: String) -> URL? {
        guard var parts = URLComponents(string: raw), parts.scheme == "https",
              let host = parts.host?.lowercased(), host.contains("."),
              host.last?.isLetter == true, !host.hasSuffix(".local"),
              !WebFetchService.policyBlocksHost(host: host, blockPrivateNetworks: true),
              parts.port == nil || parts.port == 443, parts.user == nil, parts.password == nil else { return nil }
        parts.host = host
        parts.port = nil
        parts.fragment = nil
        parts.query = nil
        if parts.path.isEmpty { parts.path = "/" }
        return parts.url
    }

    static func fetch(_ url: URL, timeout: Int, limit: Int) async throws -> String {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = Double(timeout) / 1000
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, timeoutInterval: Double(timeout) / 1000)
        request.setValue("text/html, text/plain", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              data.count <= limit, ["text/html", "text/plain", "application/xhtml+xml"].contains(http.mimeType ?? ""),
              let text = String(data: data, encoding: .utf8) else { throw Failure.unavailable }
        return text
    }

    // Only explicit timestamps from the fetched page are eligible; the model cannot supply dates.
    static func futureDates(in page: String, now: Date) -> [String: Date] {
        let pattern = #"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:Z|[+-]\d{2}:\d{2})"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [:] }
        let formatter = ISO8601DateFormatter()
        var dates: [String: Date] = [:]
        for match in regex.matches(in: page, range: NSRange(page.startIndex..., in: page)) {
            guard let range = Range(match.range, in: page) else { continue }
            let value = String(page[range])
            if let date = formatter.date(from: value), date > now { dates[value] = date }
            if dates.count == 12 { break }
        }
        return dates
    }

    enum Failure: Error { case unavailable }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
