import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct FeatureBoardDiscussionSession: Codable, Sendable {
    let accessToken: String
    let email: String
    let expiresAt: Date
}

struct FeatureBoardBug: Decodable, Identifiable, Sendable {
    let feature: FeatureBerryRoadmapFeature
    let unreadAdminCommentCount: Int
    var id: Int { feature.id }

    private enum CodingKeys: String, CodingKey {
        case unreadAdminCommentCount
    }

    init(from decoder: Decoder) throws {
        feature = try FeatureBerryRoadmapFeature(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        unreadAdminCommentCount = try container.decode(Int.self, forKey: .unreadAdminCommentCount)
        guard feature.id > 0, feature.isBug, unreadAdminCommentCount >= 0 else {
            throw DecodingError.dataCorruptedError(
                forKey: .unreadAdminCommentCount, in: container, debugDescription: "Invalid bug or unread count")
        }
    }
}

struct FeatureBoardComment: Decodable, Identifiable, Sendable {
    let id: Int
    let body: String
    let authorDisplayName: String
    let authorRole: String
    let createdAt: String

    var isAdmin: Bool { authorRole.lowercased() == "admin" }
}

private final class FeatureBoardNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct FeatureBoardDiscussionClient: Sendable {
    private static let defaultSession = URLSession(
        configuration: .ephemeral, delegate: FeatureBoardNoRedirectDelegate(), delegateQueue: nil)

    let configuration: FeatureBoardConfiguration
    private let session: URLSession

    init(configuration: FeatureBoardConfiguration, session: URLSession = defaultSession) {
        self.configuration = configuration
        self.session = session
    }

    private struct AuthenticationRequest: Encodable {
        let appShortName: String
        let identityToken: String
        let nonce: String
    }

    private struct AuthenticationResponse: Decodable {
        let accessToken: String
        let email: String
        let expiresIn: TimeInterval
    }

    private struct BugResponse: Decodable { let bugs: [FeatureBoardBug] }
    private struct CommentResponse: Decodable { let comments: [FeatureBoardComment] }
    private struct CommentRequest: Encodable { let body: String }
    private struct ReadRequest: Encodable { let lastAdminCommentId: Int }

    func authenticate(identityToken: String, nonce: String) async throws -> FeatureBoardDiscussionSession {
        let body = try JSONEncoder().encode(AuthenticationRequest(
            appShortName: configuration.appShortName, identityToken: identityToken, nonce: nonce))
        let data = try await send(path: "/api/sdk/v1/auth/apple", method: "POST", body: body)
        let response = try JSONDecoder().decode(AuthenticationResponse.self, from: data)
        guard !response.accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !response.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              response.expiresIn.isFinite, response.expiresIn > 0 else {
            throw FeatureBoardDiscussionError.invalidSession
        }
        return FeatureBoardDiscussionSession(
            accessToken: response.accessToken, email: response.email,
            expiresAt: Date().addingTimeInterval(response.expiresIn))
    }

    func fetchBugs(token: String) async throws -> [FeatureBoardBug] {
        let data = try await send(
            path: "/api/sdk/v1/bugs", method: "GET",
            query: [URLQueryItem(name: "appShortName", value: configuration.appShortName)], token: token)
        return try JSONDecoder().decode(BugResponse.self, from: data).bugs
    }

    func submitBug(title: String, description: String?, email: String, token: String) async throws {
        let suggestion = FeatureBerryFeatureSuggestion(
            appShortName: configuration.appShortName, apiKey: configuration.apiKey, email: email,
            featureName: title, description: description, isBug: true)
        _ = try await send(
            path: FeatureBoardClient.suggestionPath, method: "POST",
            body: JSONEncoder().encode(suggestion), token: token)
    }

    func fetchComments(featureID: Int, token: String?) async throws -> [FeatureBoardComment] {
        let data = try await send(
            path: "/api/sdk/v1/features/\(featureID)/comments", method: "GET",
            query: [URLQueryItem(name: "appShortName", value: configuration.appShortName)], token: token)
        return try JSONDecoder().decode(CommentResponse.self, from: data).comments
    }

    func submitComment(featureID: Int, body: String, token: String) async throws {
        _ = try await send(
            path: "/api/sdk/v1/features/\(featureID)/comments", method: "POST",
            body: JSONEncoder().encode(CommentRequest(body: body)), token: token)
    }

    func markRead(featureID: Int, lastAdminCommentID: Int, token: String) async throws {
        _ = try await send(
            path: "/api/sdk/v1/features/\(featureID)/comments/read", method: "POST",
            body: JSONEncoder().encode(ReadRequest(lastAdminCommentId: lastAdminCommentID)), token: token)
    }

    private func send(
        path: String, method: String, query: [URLQueryItem] = [], body: Data? = nil, token: String? = nil
    ) async throws -> Data {
        guard configuration.baseURL.scheme?.lowercased() == "https",
              configuration.baseURL.host != nil,
              configuration.baseURL.user == nil, configuration.baseURL.password == nil,
              var components = URLComponents(url: configuration.baseURL, resolvingAgainstBaseURL: false) else {
            throw FeatureBerryError.invalidURL
        }
        components.path = path
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw FeatureBerryError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(configuration.apiKey, forHTTPHeaderField: "X-Api-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw FeatureBoardDiscussionError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw FeatureBerryError.make(statusCode: http.statusCode, responseBody: data)
        }
        return data
    }
}

enum FeatureBoardDiscussionError: LocalizedError {
    case invalidSession, invalidResponse, keychain(Int32)

    var errorDescription: String? {
        switch self {
        case .invalidSession: "The server returned an invalid sign-in session."
        case .invalidResponse: "The server returned an invalid response."
        case let .keychain(status): "Unable to access the FeatureBerry sign-in session (Keychain error \(status))."
        }
    }
}
