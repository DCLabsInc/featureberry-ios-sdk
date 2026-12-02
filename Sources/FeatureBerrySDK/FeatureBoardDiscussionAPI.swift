import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct FeatureBoardBug: Decodable, Identifiable, Sendable {
    let feature: FeatureBerryRoadmapFeature
    let unreadAdminCommentCount: Int
    var id: Int { feature.id }

    private enum CodingKeys: String, CodingKey {
        case unreadAdminCommentCount
    }

    init(feature: FeatureBerryRoadmapFeature, unreadAdminCommentCount: Int = 0) {
        self.feature = feature
        self.unreadAdminCommentCount = unreadAdminCommentCount
    }

    init(from decoder: Decoder) throws {
        // Every entry from the bugs endpoint is a bug, even when the server omits `isBug` or the unread count.
        let decoded = try FeatureBerryRoadmapFeature(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        unreadAdminCommentCount = try container.decodeIfPresent(Int.self, forKey: .unreadAdminCommentCount) ?? 0
        feature = decoded.markedAsBug()
        guard feature.id > 0, unreadAdminCommentCount >= 0 else {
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

final class FeatureBoardNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = FeatureBoardNoRedirectDelegate()
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct FeatureBoardDiscussionClient: Sendable {
    private static let defaultSession = URLSession(
        configuration: .ephemeral, delegate: FeatureBoardNoRedirectDelegate.shared, delegateQueue: nil)

    let configuration: FeatureBoardConfiguration
    private let session: URLSession

    init(configuration: FeatureBoardConfiguration, session: URLSession = defaultSession) {
        self.configuration = configuration
        self.session = session
    }

    /// Skips malformed entries so one bad bug does not hide the rest.
    private struct BugResponse: Decodable {
        let bugs: [FeatureBoardBug]
        private struct Lossy: Decodable {
            let bug: FeatureBoardBug?
            init(from decoder: Decoder) throws { bug = try? FeatureBoardBug(from: decoder) }
        }
        private enum CodingKeys: String, CodingKey { case bugs }
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            bugs = try container.decode([Lossy].self, forKey: .bugs).compactMap(\.bug)
        }
    }
    private struct CommentResponse: Decodable { let comments: [FeatureBoardComment] }
    private struct BugSubmissionResponse: Decodable {
        let id: Int?
        let bugId: Int?
        let featureId: Int?

        var resolvedID: Int? { id ?? bugId ?? featureId }
    }
    private struct CreateSdkSubmissionRequest: Encodable {
        let appShortName: String
        let title: String
        let description: String?
    }
    private struct CommentRequest: Encodable { let appShortName: String; let body: String }
    private struct ReadRequest: Encodable { let appShortName: String; let lastAdminCommentId: Int }

    func fetchBugs(identity: FeatureBerryUserIdentity) async throws -> [FeatureBoardBug] {
        let data = try await send(
            path: "/api/sdk/v1/bugs", method: "GET",
            query: [URLQueryItem(name: "appShortName", value: configuration.appShortName)], identity: identity)
        return try JSONDecoder().decode(BugResponse.self, from: data).bugs
    }

    @discardableResult
    func submitBug(
        title: String, description: String?, identity: FeatureBerryUserIdentity
    ) async throws -> Int? {
        let data = try await send(
            path: "/api/sdk/v1/submissions/bugs", method: "POST",
            body: JSONEncoder().encode(CreateSdkSubmissionRequest(
                appShortName: configuration.appShortName,
                title: title,
                description: description)),
            identity: identity)
        return (try? JSONDecoder().decode(BugSubmissionResponse.self, from: data))?.resolvedID
    }

    func uploadBugVideo(
        bugID: Int, videoURL: URL, identity: FeatureBerryUserIdentity
    ) async throws {
        guard configuration.baseURL.scheme?.lowercased() == "https",
              configuration.baseURL.host?.isEmpty == false,
              configuration.baseURL.user == nil, configuration.baseURL.password == nil,
              var components = URLComponents(url: configuration.baseURL, resolvingAgainstBaseURL: false)
        else { throw FeatureBerryError.invalidURL }
        components.path = "/api/sdk/v1/bugs/\(bugID)/video"
        components.query = nil
        guard let endpoint = components.url else { throw FeatureBerryError.invalidURL }
        try await SessionUploader(
            apiKey: configuration.apiKey, endpoint: endpoint,
            vendorId: identity.vendorId, testerName: identity.testerName, session: session
        ).upload(videoURL: videoURL)
    }

    func fetchComments(featureID: Int, identity: FeatureBerryUserIdentity) async throws -> [FeatureBoardComment] {
        let data = try await send(
            path: "/api/sdk/v1/features/\(featureID)/comments", method: "GET",
            query: [URLQueryItem(name: "appShortName", value: configuration.appShortName)], identity: identity)
        return try JSONDecoder().decode(CommentResponse.self, from: data).comments
    }

    func submitComment(featureID: Int, body: String, identity: FeatureBerryUserIdentity) async throws {
        _ = try await send(
            path: "/api/sdk/v1/features/\(featureID)/comments", method: "POST",
            body: JSONEncoder().encode(CommentRequest(appShortName: configuration.appShortName, body: body)),
            identity: identity)
    }

    func markRead(featureID: Int, lastAdminCommentID: Int, identity: FeatureBerryUserIdentity) async throws {
        _ = try await send(
            path: "/api/sdk/v1/features/\(featureID)/comments/read", method: "POST",
            body: JSONEncoder().encode(ReadRequest(
                appShortName: configuration.appShortName, lastAdminCommentId: lastAdminCommentID)),
            identity: identity)
    }

    private func send(
        path: String, method: String, query: [URLQueryItem] = [], body: Data? = nil,
        identity: FeatureBerryUserIdentity
    ) async throws -> Data {
        guard !configuration.apiKey.isEmpty,
              !configuration.apiKey.hasPrefix("$(") else {
            throw FeatureBerryError.invalidSDKKey
        }
        guard configuration.baseURL.scheme?.lowercased() == "https",
              configuration.baseURL.host?.isEmpty == false,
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
        request.setValue(identity.vendorId, forHTTPHeaderField: "X-FeatureBerry-Vendor-Id")
        if !identity.testerName.isEmpty {
            request.setValue(identity.testerName, forHTTPHeaderField: "X-FeatureBerry-Tester-Name")
        }
        let (data, response) = try await session.data(for: request, delegate: FeatureBoardNoRedirectDelegate.shared)
        guard let http = response as? HTTPURLResponse else { throw FeatureBoardDiscussionError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw FeatureBerryError.make(statusCode: http.statusCode, responseBody: data)
        }
        return data
    }
}

enum FeatureBoardDiscussionError: LocalizedError {
    case invalidResponse
    case missingBugID

    var errorDescription: String? {
        switch self {
        case .invalidResponse: "The server returned an invalid response."
        case .missingBugID: "The server created the bug but did not return its ID."
        }
    }
}
