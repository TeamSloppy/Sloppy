import Foundation
import Testing
@testable import SloppyClientCore

@Suite struct PersonalPlannerClientTests {
    @Test func quickAddScheduleAndCheckoffUseOneTaskIdentity() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlannerFixtureTransport.self]
        let transport = URLSession(configuration: configuration)
        defer { transport.invalidateAndCancel() }
        let origin = try #require(URL(string: "https://planner-fixture.invalid"))
        let client = SloppyAPIClient(baseURL: origin, session: transport, authSessionStore: AuthSessionStore(persistence: .memory))
        #expect(try await client.fetchPersonalPlanner().items.isEmpty)
        let added = try await client.createPlannerItem(title: "Decide agenda")
        #expect(added.slot == nil)
        let start = Date(timeIntervalSince1970: 1_798_000_000)
        let slot = PersonalPlannerSlot(start: start, end: start.addingTimeInterval(3600), timeZone: "Europe/Berlin")
        let scheduled = try await client.editPlannerItem(added, title: added.title, slot: slot)
        #expect(scheduled.slot == slot)
        #expect(scheduled.reference == added.reference)
        let completed = try await client.setPlannerItemCompleted(scheduled, completed: true)
        #expect(completed.id == added.id)
        #expect(completed.completed)
        #expect(completed.revision == 3)
    }
}

private final class PlannerFixtureTransport: URLProtocol, @unchecked Sendable {
    private static let id = "F2157254-9C82-43A1-BC31-E022CA426213"

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "planner-fixture.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url else { return }
        let body: String
        let status: Int
        let item = "/v1/planner/items/\(Self.id)"
        switch (request.httpMethod, url.path) {
        case ("GET", "/v1/planner"):
            body = #"{"items":[],"reminders":[]}"#; status = 200
        case ("POST", "/v1/planner/items"):
            body = """
            {"id":"\(Self.id)","title":"Decide agenda","completed":false,"revision":1}
            """; status = 200
        case ("PATCH", item):
            body = Self.slotted(completed: false, revision: 2); status = 200
        case ("POST", item + "/completion"):
            body = Self.slotted(completed: true, revision: 3); status = 200
        default:
            body = "{}"; status = 404
        }
        guard let reply = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                          headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func slotted(completed: Bool, revision: Int) -> String {
        let iso = ISO8601DateFormatter()
        let start = Date(timeIntervalSince1970: 1_798_000_000)
        return """
        {"id":"\(id)","title":"Decide agenda","completed":\(completed),"revision":\(revision),"slot":{
        "start":"\(iso.string(from: start))","end":"\(iso.string(from: start.addingTimeInterval(3600)))","timeZone":"Europe/Berlin"}}
        """
    }
}
