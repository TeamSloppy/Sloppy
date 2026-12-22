import Foundation
import CryptoExtras
import NIOCore
import NIOHTTP1
import NIOPosix

enum ChatGPTPlanCallback {
    static func bind(onCallback: @escaping @Sendable ([String: String]) async -> Bool?) async throws -> Channel {
        let bootstrap = ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.pipeline.configureHTTPServerPipeline().flatMap {
                    channel.pipeline.addHandler(Handler(onCallback: onCallback))
                }
            }
        if let listener = try? await bootstrap.bind(host: "127.0.0.1", port: 1455).get() {
            return listener
        }
        return try await bootstrap.bind(host: "127.0.0.1", port: 0).get()
    }

    private final class Handler: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = HTTPServerRequestPart
        private let onCallback: @Sendable ([String: String]) async -> Bool?

        init(onCallback: @escaping @Sendable ([String: String]) async -> Bool?) {
            self.onCallback = onCallback
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            guard case .head(let head) = unwrapInboundIn(data) else { return }
            let channel = context.channel
            Task { [onCallback] in
                let outcome: Bool?
                if head.method == .GET, let query = Self.callbackQuery(head.uri) {
                    outcome = await onCallback(query)
                } else {
                    outcome = nil
                }
                let message = switch outcome {
                case true?: "ChatGPT is connected. You can close this tab and return to Sloppy."
                case false?: "ChatGPT sign-in failed. Return to Sloppy to see the connection status."
                case nil: "Invalid ChatGPT sign-in callback."
                }
                let headers = HTTPHeaders([
                    ("Content-Type", "text/plain; charset=utf-8"), ("Cache-Control", "no-store"),
                    ("Referrer-Policy", "no-referrer"), ("Connection", "close"),
                    ("Content-Length", String(message.utf8.count))
                ])
                let status: HTTPResponseStatus = outcome == true ? .ok : .badRequest
                try? await channel.writeAndFlush(HTTPServerResponsePart.head(.init(version: .http1_1, status: status, headers: headers))).get()
                try? await channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(string: message)))).get()
                try? await channel.writeAndFlush(HTTPServerResponsePart.end(nil)).get()
                channel.close(promise: nil)
            }
        }

        private static func callbackQuery(_ uri: String) -> [String: String]? {
            guard let url = URLComponents(string: uri), url.scheme == nil, url.host == nil,
                  url.path == ChatGPTPlanOAuthService.callbackPath else { return nil }
            var result: [String: String] = [:]
            for item in url.queryItems ?? [] {
                guard let value = item.value, result[item.name] == nil else { return nil }
                result[item.name] = value
            }
            return result
        }
    }
}

struct ChatGPTPlanIdentity {
    let subject: String
    let email: String?

    private struct KeySet: Decodable {
        struct Key: Decodable {
            let kid: String
            let kty: String
            let alg: String?
            let use: String?
            let n: String?
            let e: String?
        }
        let keys: [Key]
    }

    static func verify(_ token: String, jwks: Data, clientID: String, nonce: String, now: Date = Date()) throws -> Self {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let headerData = decode(parts[0]), let payloadData = decode(parts[1]),
              let signature = decode(parts[2]),
              let header = try JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              header["alg"] as? String == "RS256", header["crit"] == nil,
              let keyID = header["kid"] as? String, !keyID.isEmpty else {
            throw ChatGPTPlanOAuthService.Failure.identity
        }

        let keys = try JSONDecoder().decode(KeySet.self, from: jwks).keys
        guard let key = keys.first(where: { $0.kid == keyID && $0.kty == "RSA" && ($0.alg ?? "RS256") == "RS256"
            && ($0.use ?? "sig") == "sig" }), let n = key.n.flatMap({ decode($0[...]) }),
              let e = key.e.flatMap({ decode($0[...]) }) else { throw ChatGPTPlanOAuthService.Failure.identity }
        let publicKey = try _RSA.Signing.PublicKey(n: n, e: e)
        let signingInput = Data((parts[0] + "." + parts[1]).utf8)
        guard publicKey.isValidSignature(.init(rawRepresentation: signature), for: signingInput, padding: .insecurePKCS1v1_5),
              let payload = try JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              payload["iss"] as? String == ChatGPTPlanOAuthService.issuer,
              payload["nonce"] as? String == nonce,
              let expiration = payload["exp"] as? TimeInterval, expiration > now.timeIntervalSince1970,
              let subject = payload["sub"] as? String, !subject.isEmpty else {
            throw ChatGPTPlanOAuthService.Failure.identity
        }

        let audience = payload["aud"] as? [String] ?? (payload["aud"] as? String).map { [$0] } ?? []
        let authorizedParty = payload["azp"] as? String
        guard audience.contains(clientID), audience.count == 1 || authorizedParty == clientID,
              authorizedParty == nil || authorizedParty == clientID else { throw ChatGPTPlanOAuthService.Failure.identity }
        return .init(subject: subject, email: payload["email_verified"] as? Bool == true ? payload["email"] as? String : nil)
    }

    private static func decode(_ encoded: Substring) -> Data? {
        let base64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4))
    }
}
