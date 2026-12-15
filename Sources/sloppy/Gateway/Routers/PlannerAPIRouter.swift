import Foundation
import Protocols

struct PlannerAPIRouter: APIRouter {
    let service: CoreService

    func configure(on router: CoreRouterRegistrar) {
        let prefix = "/v1/planner"
        router.get(prefix) { request in
            await respond(request) { planner, owner in try await planner.snapshot(owner: owner) }
        }
        router.post(prefix + "/items") { request in
            await respond(request) { planner, owner in
                guard let draft = request.decode(PlannerDraft.self) else { throw PersonalPlanner.Failure.invalidItem }
                return try await planner.create(draft, owner: owner)
            }
        }
        router.patch(prefix + "/items/:id") { request in
            await respond(request) { planner, owner in
                guard let edit = request.decode(PlannerEdit.self) else { throw PersonalPlanner.Failure.invalidItem }
                return try await planner.edit(edit, id: try itemID(request), owner: owner)
            }
        }
        router.post(prefix + "/items/:id/completion") { request in
            await respond(request) { planner, owner in
                guard let completion = request.decode(PlannerCompletion.self) else { throw PersonalPlanner.Failure.invalidItem }
                return try await planner.complete(completion, id: try itemID(request), owner: owner)
            }
        }
    }

    private func itemID(_ request: HTTPRequest) throws -> UUID {
        guard let raw = request.pathParam("id"), let id = UUID(uuidString: raw) else { throw PersonalPlanner.Failure.notFound }
        return id
    }

    private func respond<Value: Encodable & Sendable>(
        _ request: HTTPRequest, operation: (PersonalPlanner, String) async throws -> Value
    ) async -> CoreRouterResponse {
        guard request.header("origin")?.lowercased() != "null" else { return error(403, "permission_denied") }
        if request.method != .get {
            let mime = request.header("content-type")?.split(separator: ";").first?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard mime == "application/json" else { return error(415, "expected_json") }
        }
        guard let principal = await service.sitePrincipal(for: request) else { return error(401, "unauthorized") }
        do {
            let result = try await operation(await service.personalPlanner, principal.id)
            var response = CoreRouter.encodable(status: 200, payload: result)
            response.headers["cache-control"] = "no-store"
            return response
        } catch let failure as PersonalPlanner.Failure {
            let status = switch failure {
            case .invalidItem: 400
            case .notFound: 404
            case .conflict: 409
            case .capacity: 429
            }
            return error(status, failure.rawValue)
        } catch {
            return self.error(500, "planner_storage_error")
        }
    }

    private func error(_ status: Int, _ code: String) -> CoreRouterResponse {
        var response = CoreRouter.json(status: status, payload: ["error": code])
        response.headers["cache-control"] = "no-store"
        return response
    }
}
