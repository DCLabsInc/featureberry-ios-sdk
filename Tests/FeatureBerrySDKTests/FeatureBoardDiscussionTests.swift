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
        case ("GET", "/api/sdk/v1/features/4/comments"):
            status = 200
            body = #"{"comments":[{"id":8,"body":"Please retry","authorDisplayName":"Support","authorRole":"Admin","createdAt":"2026-12-01T10:00:00Z"}]}"#
        case ("GET", "/api/sdk/v1/features/401/comments"):
            status = 401
            body = ""
        case ("GET", "/api/sdk/v1/features/302/comments"):
            status = 302
            body = ""
        case ("POST", "/api/sdk/v1/submissions/bugs"):
            status = 200
            body = #"{"id":44}"#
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
        #expect(comments.count == 1)
        #expect(comments[0].isAdmin)
        try await client.markRead(featureID: 4, lastAdminCommentID: 8, identity: identity)
        try await client.submitComment(featureID: 4, body: "Still broken", identity: identity)
        let bugID = try await client.submitBug(title: "Crash", description: nil, identity: identity)
        #expect(bugID == 44)
        let videoURL = FileManager.default.temporaryDirectory.appendingPathComponent(
            "discussion-\(UUID().uuidString).mp4")
        try Data("video".utf8).write(to: videoURL)
        defer { try? FileManager.default.removeItem(at: videoURL) }
        try await client.uploadBugVideo(bugID: 44, videoURL: videoURL, identity: identity)

        let captured = DiscussionMockProtocol.log.take()
        let requests = captured.map(\.request)
        try #require(requests.count == 6)
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "X-Api-Key") == "sdk-key" })
        #expect(requests.allSatisfy {
            $0.value(forHTTPHeaderField: "X-FeatureBerry-Vendor-Id") == identity.vendorId
                && $0.value(forHTTPHeaderField: "X-FeatureBerry-Tester-Name") == identity.testerName
                && $0.value(forHTTPHeaderField: "Authorization") == nil
        })
        #expect(URLComponents(url: try #require(requests[0].url), resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "appShortName" })?.value == "Example")
        let readData = try #require(captured[2].body)
        let readBody = try #require(JSONSerialization.jsonObject(with: readData) as? [String: Any])
        #expect(readBody["lastAdminCommentId"] as? Int == 8)
        let commentData = try #require(captured[3].body)
        let commentBody = try #require(JSONSerialization.jsonObject(with: commentData) as? [String: Any])
        #expect(commentBody["body"] as? String == "Still broken")
        let bugData = try #require(captured[4].body)
        let bugBody = try #require(JSONSerialization.jsonObject(with: bugData) as? [String: Any])
        #expect(requests[4].url?.path == "/api/sdk/v1/submissions/bugs")
        #expect(bugBody["title"] as? String == "Crash")
        #expect(bugBody["appShortName"] as? String == "Example")
        #expect(bugBody["description"] == nil)
        #expect(requests[5].url?.path == "/api/sdk/v1/bugs/44/video")
        #expect(requests[5].value(forHTTPHeaderField: "Content-Type")?
            .hasPrefix("multipart/form-data; boundary=") == true)
        #expect(String(decoding: try #require(captured[5].body), as: UTF8.self)
            .contains("name=\"video\""))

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

    @Test func bugListRejectsInvalidUnreadCounts() {
        let json = #"{"id":1,"title":"Bug","isBug":true,"unreadAdminCommentCount":-1}"#
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(FeatureBoardBug.self, from: Data(json.utf8))
        }
    }

    @Test func bugListToleratesMissingBugFlagAndUnreadCount() throws {
        let json = #"{"id":7,"title":"Older server bug"}"#
        let bug = try JSONDecoder().decode(FeatureBoardBug.self, from: Data(json.utf8))
        #expect(bug.feature.isBug)
        #expect(bug.unreadAdminCommentCount == 0)
    }
}
