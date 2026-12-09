import Foundation
import Logging

/// Authenticated management and JSON asset transport only. Never serve package content as a document.
struct UIPluginsAPIRouter: APIRouter {
    private struct Archive: Codable { let archiveBase64: String }
    private struct Activation: Decodable { let previewId: UUID; let grants: [String] }
    private struct Grants: Decodable { let grants: [String] }
    private let logger = Logger.sloppy(label: "sloppy.ui-plugins.api")
    let service: CoreService

    func configure(on router: CoreRouterRegistrar) {
        let prefix = "/v1/ui-plugins"
        router.get(prefix) { request in
            await respond(request) { registry, owner in try await registry.list(owner: owner) }
        }
        router.post(prefix + "/preview") { request in
            await respond(request) { registry, owner in
                guard let payload = request.decode(Archive.self),
                      payload.archiveBase64.utf8.count <= ((UIPluginPackage.maximumBytes + 2) / 3) * 4,
                      let archive = Data(base64Encoded: payload.archiveBase64) else { throw UIPluginError.invalidPackage }
                return try await registry.preview(archive: archive, owner: owner)
            }
        }
        router.post(prefix + "/activate") { request in
            await respond(request) { registry, owner in
                guard let payload = request.decode(Activation.self) else { throw UIPluginError.invalidGrant }
                return try await registry.activate(previewId: payload.previewId, grants: payload.grants, owner: owner)
            }
        }
        router.patch(prefix + "/:id") { request in
            await respond(request) { registry, owner in
                guard let payload = request.decode(Grants.self) else { throw UIPluginError.invalidGrant }
                return try await registry.setGrants(payload.grants, id: request.pathParam("id") ?? "", owner: owner)
            }
        }
        router.delete(prefix + "/:id") { request in
            await respond(request) { registry, owner in
                try await registry.remove(id: request.pathParam("id") ?? "", owner: owner)
                return ["deleted": true]
            }
        }
        router.get(prefix + "/:id/package") { request in
            await respond(request) { registry, owner in
                let archive = try await registry.package(id: request.pathParam("id") ?? "", owner: owner)
                return Archive(archiveBase64: archive.base64EncodedString())
            }
        }
        router.get(prefix + "/:id/panel") { request in
            await respond(request) { registry, owner in
                try await registry.panel(id: request.pathParam("id") ?? "", owner: owner)
            }
        }
        router.get(prefix + "/:id/health") { request in
            await respond(request) { registry, owner in
                try await registry.health(id: request.pathParam("id") ?? "", owner: owner)
            }
        }
        router.post(prefix + "/:id/refresh") { request in
            await respond(request) { registry, owner in
                try await registry.refresh(id: request.pathParam("id") ?? "", owner: owner)
            }
        }
    }

    private func respond<Value: Encodable & Sendable>(
        _ request: HTTPRequest,
        operation: (UIPluginRegistry, String) async throws -> Value
    ) async -> CoreRouterResponse {
        // Opaque-origin documents (the supported Dashboard sandbox) are not management clients.
        guard request.header("origin")?.lowercased() != "null" else { return error(403, "permission_denied") }
        if request.method != .get {
            let mime = request.header("content-type")?.split(separator: ";").first?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard mime == "application/json" else { return error(415, "expected_json") }
        }
        guard let principal = await service.sitePrincipal(for: request) else { return error(401, "unauthorized") }
        do {
            let payload = try await operation(await service.uiPluginRegistry, principal.id)
            var response = CoreRouter.encodable(status: 200, payload: payload)
            response.headers["cache-control"] = "no-store"
            response.headers["x-content-type-options"] = "nosniff"
            return response
        } catch let failure as UIPluginError {
            let status = switch failure {
            case .invalidPackage, .unsupportedPermission, .invalidGrant: 400
            case .notFound: 404
            case .permissionDenied: 403
            case .stalePreview: 409
            case .capacity: 429
            }
            return error(status, failure.rawValue)
        } catch {
            logger.warning("UI plugin operation failed", metadata: ["errorType": "\(type(of: error))"])
            return self.error(500, "ui_plugin_storage_error")
        }
    }

    private func error(_ status: Int, _ code: String) -> CoreRouterResponse {
        var response = CoreRouter.json(status: status, payload: ["error": code])
        response.headers["cache-control"] = "no-store"
        response.headers["x-content-type-options"] = "nosniff"
        return response
    }
}
