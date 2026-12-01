import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import FeatureBerrySDK

#if canImport(UIKit) && canImport(SwiftUI) && canImport(AuthenticationServices) && canImport(ReplayKit)
private final class DiscussionMemoryStore: FeatureBoardSessionStoring {
    var session: FeatureBoardDiscussionSession?
    func read() throws -> FeatureBoardDiscussionSession? { session }
    func write(_ session: FeatureBoardDiscussionSession) throws { self.session = session }
    func clear() throws { session = nil }
}
#endif

private struct DiscussionRecordedRequest {
    let request: URLRequest
    let body: Data?
}

private final class DiscussionRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [DiscussionRecordedRequest] = []

    func append(_ request: DiscussionRecordedRequest) {
        lock.lock()
        defer { lock.unlock() }
        values.append(request)
    }

    func take() -> [DiscussionRecordedRequest] {
        lock.lock()
        defer { lock.unlock() }
        let requests = values
        values.removeAll()
        return requests
    }
}

private final class DiscussionMockProtocol: URLProtocol, @unchecked Sendable {
    static let log = DiscussionRequestLog()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var bodyData = request.httpBody
        if bodyData == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            bodyData = data
        }
        Self.log.append(DiscussionRecordedRequest(request: request, body: bodyData))
        let path = request.url!.path
        let body: String
        let status: Int
        switch (request.httpMethod, path) {
        case ("POST", "/api/sdk/v1/auth/apple"):
            status = 200
            body = #"{"accessToken":"session-token","email":"user@example.com","expiresIn":3600}"#
        case ("GET", "/api/sdk/v1/bugs"):
            status = 200
            body = #"{"bugs":[{"id":4,"title":"Crash","isBug":true,"unreadAdminCommentCount":2}]}"#
        case ("GET", "/api/sdk/v1/features/4/comments"):
            status = 200
            body = #"{"comments":[{"id":8,"body":"Please retry","authorDisplayName":"Support","authorRole":"Admin","createdAt":"2026-12-01T10:00:00Z"}]}"#
        case ("GET", "/api/sdk/v1/features/401/comments"):
            status = 401
            body = ""
        case ("GET", "/api/sdk/v1/features/302/comments"):
            status = 302
            body = ""
        default:
            status = 204
            body = ""
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite struct FeatureBoardDiscussionTests {
    #if canImport(UIKit) && canImport(SwiftUI) && canImport(AuthenticationServices) && canImport(ReplayKit)
    @Test @MainActor func signInSessionIsRestoredAndClearedOnUnauthorized() throws {
        let configuration = FeatureBoardConfiguration(
            appShortName: "discussion-test-\(UUID().uuidString)", apiKey: "key",
            baseURL: URL(string: "https://example.com")!)
        let store = DiscussionMemoryStore()
        let auth = FeatureBoardAuthentication(configuration: configuration, store: store)
        try auth.storeSession(FeatureBoardDiscussionSession(
            accessToken: "test-token", email: "tester@example.com", expiresAt: Date().addingTimeInterval(3600)))
        let restored = FeatureBoardAuthentication(configuration: configuration, store: store)
        #expect(restored.validSession?.accessToken == "test-token")
        _ = restored.handle(FeatureBerryError.badStatus(401))
        #expect(FeatureBoardAuthentication(configuration: configuration, store: store).validSession == nil)
        try auth.storeSession(FeatureBoardDiscussionSession(
            accessToken: "expired", email: "tester@example.com", expiresAt: Date().addingTimeInterval(-1)))
        #expect(FeatureBoardAuthentication(configuration: configuration, store: store).validSession == nil)
        #expect(store.session == nil)
    }
    #endif

    @Test func authenticatedBugAndCommentRequestsUseTheProposedContract() async throws {
        _ = DiscussionMockProtocol.log.take()
        let configuration = FeatureBoardConfiguration(
            appShortName: "Example", apiKey: "sdk-key", baseURL: URL(string: "https://example.com")!)
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [DiscussionMockProtocol.self]
        let session = URLSession(configuration: sessionConfiguration)
        defer { session.invalidateAndCancel() }
        let client = FeatureBoardDiscussionClient(configuration: configuration, session: session)

        let user = try await client.authenticate(identityToken: "apple-token", nonce: "raw-nonce")
        #expect(user.accessToken == "session-token")
        #expect(user.email == "user@example.com")
        #expect(user.expiresAt.timeIntervalSinceNow > 3500)
        let bugs = try await client.fetchBugs(token: user.accessToken)
        #expect(bugs.count == 1)
        #expect(bugs[0].feature.isBug)
        #expect(bugs[0].unreadAdminCommentCount == 2)
        let comments = try await client.fetchComments(featureID: 4, token: user.accessToken)
        #expect(comments.count == 1)
        #expect(comments[0].isAdmin)
        try await client.markRead(featureID: 4, lastAdminCommentID: 8, token: user.accessToken)
        try await client.submitComment(featureID: 4, body: "Still broken", token: user.accessToken)
        try await client.submitBug(
            title: "Crash", description: nil, email: user.email, token: user.accessToken)
        _ = try await client.fetchComments(featureID: 4, token: nil)

        let captured = DiscussionMockProtocol.log.take()
        let requests = captured.map(\.request)
        try #require(requests.count == 7)
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "X-Api-Key") == "sdk-key" })
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == nil)
        #expect(requests[1...5].allSatisfy {
            $0.value(forHTTPHeaderField: "Authorization") == "Bearer session-token"
        })
        #expect(requests[6].value(forHTTPHeaderField: "Authorization") == nil)
        #expect(URLComponents(url: try #require(requests[1].url), resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "appShortName" })?.value == "Example")
        let authData = try #require(captured[0].body)
        let authBody = try #require(JSONSerialization.jsonObject(with: authData) as? [String: Any])
        #expect(authBody["identityToken"] as? String == "apple-token")
        #expect(authBody["nonce"] as? String == "raw-nonce")
        let readData = try #require(captured[3].body)
        let readBody = try #require(JSONSerialization.jsonObject(with: readData) as? [String: Any])
        #expect(readBody["lastAdminCommentId"] as? Int == 8)
        let commentData = try #require(captured[4].body)
        let commentBody = try #require(JSONSerialization.jsonObject(with: commentData) as? [String: Any])
        #expect(commentBody["body"] as? String == "Still broken")
        let bugData = try #require(captured[5].body)
        let bugBody = try #require(JSONSerialization.jsonObject(with: bugData) as? [String: Any])
        #expect(bugBody["isBug"] as? Bool == true)
        #expect(bugBody["featureName"] as? String == "Crash")

        await #expect(throws: FeatureBerryError.badStatus(401)) {
            try await client.fetchComments(featureID: 401, token: user.accessToken)
        }
        await #expect(throws: FeatureBerryError.badStatus(302)) {
            try await client.fetchComments(featureID: 302, token: user.accessToken)
        }
    }

    @Test func discussionRequestsRejectInsecureURLs() async {
        let client = FeatureBoardDiscussionClient(configuration: .init(
            appShortName: "Example", apiKey: "key", baseURL: URL(string: "http://example.com")!))
        await #expect(throws: FeatureBerryError.invalidURL) {
            try await client.fetchBugs(token: "secret")
        }
    }

    @Test func bugListRejectsNonBugsAndInvalidUnreadCounts() {
        for json in [
            #"{"id":1,"title":"Not a bug","isBug":false,"unreadAdminCommentCount":0}"#,
            #"{"id":1,"title":"Bug","isBug":true,"unreadAdminCommentCount":-1}"#
        ] {
            #expect(throws: DecodingError.self) {
                try JSONDecoder().decode(FeatureBoardBug.self, from: Data(json.utf8))
            }
        }
    }
}
