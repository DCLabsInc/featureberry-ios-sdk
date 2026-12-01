import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import FeatureBerrySDK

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
        case ("GET", "/api/sdk/v1/bugs"):
            status = 200
            body = #"{"bugs":[{"id":4,"title":"Crash","isBug":true,"unreadAdminCommentCount":2}]}"#
        case ("GET", "/api/sdk/v1/comments/unread"):
            status = 200
            body = #"{"unreadAdminCommentCount":3}"#
        case ("GET", "/api/sdk/v1/features/4/comments"):
            status = 200
            body = """
            {"comments":[
              {"id":8,"body":"Please retry","authorDisplayName":"Support","authorRole":"Admin","createdAt":"2026-12-01T10:00:00Z"},
              {"id":9,"body":"Any update?","authorDisplayName":"Support","authorRole":"Admin","createdAt":"2026-12-01T10:01:00Z"},
              {"id":10,"body":"Still broken","authorDisplayName":"Tester","authorRole":"User","createdAt":"2026-12-01T10:02:00Z"}
            ]}
            """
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
    @Test func bugAndCommentRequestsUseVendorIdentity() async throws {
        _ = DiscussionMockProtocol.log.take()
        let configuration = FeatureBoardConfiguration(
            appShortName: "Example", apiKey: "sdk-key", baseURL: URL(string: "https://example.com")!)
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [DiscussionMockProtocol.self]
        let session = URLSession(configuration: sessionConfiguration)
        defer { session.invalidateAndCancel() }
        let client = FeatureBoardDiscussionClient(configuration: configuration, session: session)

        let identity = FeatureBerryUserIdentity(
            vendorId: "12345678-1234-1234-1234-123456789012", testerName: "HappyBunny9012")
        let bugs = try await client.fetchBugs(identity: identity)
        #expect(bugs.count == 1)
        #expect(bugs[0].feature.isBug)
        #expect(bugs[0].unreadAdminCommentCount == 2)
        let comments = try await client.fetchComments(featureID: 4, identity: identity)
        #expect(comments.count == 3)
        #expect(comments[0].isAdmin)
        #expect(try await client.fetchUnreadAdminComments(identity: identity) == 3)
        #expect(try await client.markAdminCommentsRead(featureID: 4, comments: comments, identity: identity))
        #expect(try await client.markAdminCommentsRead(featureID: 5, comments: comments, identity: identity))
        #expect(try await !client.markAdminCommentsRead(featureID: 5, comments: [], identity: identity))
        try await client.submitComment(featureID: 4, body: "Still broken", identity: identity)
        try await client.submitBug(title: "Crash", description: nil, identity: identity)

        let captured = DiscussionMockProtocol.log.take()
        let requests = captured.map(\.request)
        try #require(requests.count == 7)
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "X-Api-Key") == "sdk-key" })
        #expect(requests.allSatisfy {
            $0.value(forHTTPHeaderField: "X-FeatureBerry-Vendor-Id") == identity.vendorId
                && $0.value(forHTTPHeaderField: "X-FeatureBerry-Tester-Name") == identity.testerName
                && $0.value(forHTTPHeaderField: "Authorization") == nil
        })
        #expect(URLComponents(url: try #require(requests[0].url), resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "appShortName" })?.value == "Example")
        #expect(requests[2].url?.path == "/api/sdk/v1/comments/unread")
        #expect(URLComponents(url: try #require(requests[2].url), resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "appShortName" })?.value == "Example")
        #expect(requests[4].url?.path == "/api/sdk/v1/features/5/comments/read")
        let readData = try #require(captured[3].body)
        let readBody = try #require(JSONSerialization.jsonObject(with: readData) as? [String: Any])
        #expect(readBody["lastAdminCommentId"] as? Int == 9)
        let commentData = try #require(captured[5].body)
        let commentBody = try #require(JSONSerialization.jsonObject(with: commentData) as? [String: Any])
        #expect(commentBody["body"] as? String == "Still broken")
        let bugData = try #require(captured[6].body)
        let bugBody = try #require(JSONSerialization.jsonObject(with: bugData) as? [String: Any])
        #expect(bugBody["isBug"] as? Bool == true)
        #expect(bugBody["featureName"] as? String == "Crash")
        #expect(bugBody["vendorId"] as? String == identity.vendorId)
        #expect(bugBody["testerName"] as? String == identity.testerName)
        #expect(bugBody["email"] == nil)

        await #expect(throws: FeatureBerryError.badStatus(401)) {
            try await client.fetchComments(featureID: 401, identity: identity)
        }
        await #expect(throws: FeatureBerryError.badStatus(302)) {
            try await client.fetchComments(featureID: 302, identity: identity)
        }
    }

    @Test func discussionRequestsRejectInsecureURLs() async {
        let client = FeatureBoardDiscussionClient(configuration: .init(
            appShortName: "Example", apiKey: "key", baseURL: URL(string: "http://example.com")!))
        await #expect(throws: FeatureBerryError.invalidURL) {
            try await client.fetchBugs(identity: .init(vendorId: "vendor", testerName: "Tester1234"))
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
            #expect(throws: DecodingError.self) {
                try JSONDecoder().decode(FeatureBoardUnreadComments.self, from: Data(#"{"unreadAdminCommentCount":-1}"#.utf8))
            }
        }
    }
}
