import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import FeatureBerrySDK

private final class BoardRoadmapFallbackProtocol: URLProtocol, @unchecked Sendable {
    static let identityHeaderSeen = NSLockingBox(false)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let hasIdentity = request.value(forHTTPHeaderField: "X-FeatureBerry-Vendor-Id") != nil
        let status = hasIdentity ? 500 : 200
        if hasIdentity { Self.identityHeaderSeen.set(true) }
        let data = Data(#"{"features":[{"id":7,"title":"Fallback"}]}"#.utf8)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class NSLockingBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ value: Value) {
        lock.lock()
        defer { lock.unlock() }
        self.value = value
    }
}

#if canImport(UIKit) && canImport(SwiftUI) && canImport(ReplayKit)
import Observation
import UIKit

private final class BoardObservationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() {
        lock.lock()
        defer { lock.unlock() }
        value += 1
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
#endif

@Suite struct FeatureBoardTests {
    #if canImport(UIKit) && canImport(SwiftUI) && canImport(ReplayKit)
    @Test @MainActor func originalBoardEntryPointsRemainAvailableAsFunctionReferences() {
        let button = FeatureBerryFeatureBoardButton.init(appShortName:apiKey:baseURL:title:)
        let present = FeatureBerryFeatureBoard.present(from:appShortName:apiKey:baseURL:)
        let suggestion = FeatureBerryFeatureSuggestion.init(
            appShortName:title:description:)
        _ = button
        _ = present
        _ = suggestion
    }

    @Test @MainActor func settingsStateTracksTestingModeAndBoardCounts() throws {
        let previousClient = FeatureBerry.client
        let previousTestingMode = FeatureBerry.userIsTesting
        defer {
            FeatureBerry.client = previousClient
            FeatureBerry.userIsTesting = previousTestingMode
        }
        let configuration = FeatureBoardConfiguration(
            appShortName: "settings-test", apiKey: "key", baseURL: URL(string: "https://example.com")!)
        FeatureBerry.client = FeatureBerryFeatureClient(
            apiKey: configuration.apiKey, appShortName: configuration.appShortName, baseURL: configuration.baseURL)
        let sdk = FeatureBoardSDK.shared
        sdk.openReportBug()
        #expect(sdk.destination == .reportBug)
        sdk.openFeatureRequests()
        #expect(sdk.destination == .featureRequests)
        sdk.openTestFeatures()
        #expect(sdk.destination == .testFeatures)
        sdk.openUpdates()
        #expect(sdk.destination == .updates)
        #expect(sdk.destination?.kind == .updates)
        let defaults = UserDefaults.standard
        let presentationKey = FeatureBerry.whatsNewPresentationKey
        let previousVersion = defaults.object(forKey: presentationKey)
        defer { defaults.set(previousVersion, forKey: presentationKey) }
        try #require(!FeatureBerry.shouldAlwaysShowWhatsNew(from: Bundle.main.infoDictionary))
        if let version = FeatureBerry.whatsNewVersion(from: Bundle.main.infoDictionary) {
            defaults.set(version, forKey: presentationKey)
        }
        FeatureBerry.CheckWhatsNew(releaseCodeword: " release-v2 ")
        #expect(sdk.registeredReleaseCodeword(for: configuration) == "release-v2")
        let differentApp = FeatureBoardConfiguration(
            appShortName: "another-app", apiKey: "key", baseURL: configuration.baseURL)
        #expect(sdk.registeredReleaseCodeword(for: differentApp) == nil)
        sdk.dismissDestination()
        #expect(sdk.destination == nil)
        sdk.openUpdates()
        #expect(sdk.destination == .updates)
        sdk.dismissDestination()
        FeatureBerry.userIsTesting = false
        let testingChanges = BoardObservationCounter()
        withObservationTracking {
            _ = sdk.isTestMode
        } onChange: {
            testingChanges.increment()
        }
        FeatureBerry.userIsTesting = true
        #expect(sdk.isTestMode)
        #expect(testingChanges.count == 1)
        sdk.isTestMode = false
        #expect(!FeatureBerry.userIsTesting)

        let response = try JSONDecoder().decode(FeatureBerryRoadmapResponse.self, from: Data("""
        {"features":[
          {"id":1,"title":"Open","status":"Backlog"},
          {"id":2,"title":"Testing","horizon":"Testing"},
          {"id":3,"title":"Testing too","horizon":"Testing"},
          {"id":4,"title":"Closed","status":"Done"},
          {"id":5,"title":"Bug","isBug":true,"status":"Backlog"}
        ]}
        """.utf8))
        let countChanges = BoardObservationCounter()
        withObservationTracking {
            _ = sdk.testFeatureCount
        } onChange: {
            countChanges.increment()
        }
        sdk.updateCounts(response, configuration: configuration)
        #expect(sdk.featureRequestCount == 1)
        #expect(sdk.testFeatureCount == 2)
        #expect(countChanges.count == 1)

        let otherConfiguration = FeatureBoardConfiguration(
            appShortName: "other", apiKey: "key", baseURL: configuration.baseURL)
        let empty = try JSONDecoder().decode(FeatureBerryRoadmapResponse.self, from: Data("[]".utf8))
        sdk.updateCounts(empty, configuration: otherConfiguration)
        #expect(sdk.featureRequestCount == 1)
        #expect(sdk.testFeatureCount == 2)
        sdk.updateCounts(empty, configuration: configuration)
        #expect(sdk.featureRequestCount == 0)
        #expect(sdk.testFeatureCount == 0)
    }
    #endif

    @Test func initialBoardTabMapsToRequestedTab() {
        #expect(FeatureBerryFeatureBoardInitialTab.open.boardTab == .open)
        #expect(FeatureBerryFeatureBoardInitialTab.testing.boardTab == .testing)
    }

    @Test func roadmapRetriesWithoutIdentityAfterServerError() async throws {
        BoardRoadmapFallbackProtocol.identityHeaderSeen.set(false)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BoardRoadmapFallbackProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = FeatureBoardClient(
            configuration: .init(
                appShortName: "Sample", apiKey: "key",
                baseURL: URL(string: "https://example.com")!),
            session: session)
        let response = try await client.fetchFeatures(identity: .init(
            vendorId: "12345678-1234-1234-1234-123456789012", testerName: "Tester1234"))
        #expect(BoardRoadmapFallbackProtocol.identityHeaderSeen.get())
        #expect(response.features.map(\.id) == [7])
    }

    @Test func roadmapDecodesUnreadCommentsAndMedia() throws {
        let data = Data(#"""
        {"features":[{
          "id":9,"title":"Share photos","status":"Backlog","unreadAdminCommentCount":3,
          "attachments":[
            {"url":"https://cdn.example.com/photo.jpg","mimeType":"image/jpeg"},
            {"fileUrl":"/videos/demo.mp4","type":"video/mp4"}
          ]
        }]}
        """#.utf8)
        let feature = try #require(JSONDecoder().decode(
            FeatureBerryRoadmapResponse.self, from: data).features.first)
        #expect(feature.unreadAdminCommentCount == 3)
        #expect(feature.attachments.count == 2)
        #expect(!feature.attachments[0].isVideo)
        #expect(feature.attachments[1].isVideo)
    }

    @Test @MainActor func boardRecordingContextRestoresBugDraft() throws {
        let context = BoardRecordingContext(
            appShortName: "StepDog", baseURL: URL(string: "https://example.com")!,
            codeword: "", email: "", feedback: "", bugTitle: "Crash on save",
            bugDescription: "The app quits")
        let restored = try JSONDecoder().decode(
            BoardRecordingContext.self, from: JSONEncoder().encode(context))
        #expect(restored.isBugReport)
        #expect(restored.bugTitle == "Crash on save")
        #expect(restored.bugDescription == "The app quits")
    }

    @Test func boardKindsFilterFeaturesAndOrderUpdatesNewestFirst() throws {
        let json = """
        {"features":[
         {"id":1,"title":"Req","horizon":"Future"},
         {"id":2,"title":"Bug","horizon":"Future","isBug":true},
         {"id":3,"title":"Test","horizon":"Testing"},
         {"id":4,"title":"Old","horizon":"Shipped","shippedAt":"2024-01-01T00:00:00Z"},
         {"id":5,"title":"New","horizon":"Shipped","shippedAt":"2025-06-01T12:00:00.500Z"},
         {"id":6,"title":"Undated","horizon":"Shipped"}
        ]}
        """
        let all = try JSONDecoder().decode(FeatureBerryRoadmapResponse.self, from: Data(json.utf8)).features
        #expect(FeatureBoardKind.featureRequests.features(in: all).map(\.id) == [1])
        #expect(FeatureBoardKind.testing.features(in: all).map(\.id) == [3])
        #expect(FeatureBoardKind.updates.features(in: all).map(\.id) == [5, 4, 6])
    }

    @Test func reachedRequestOmitsMissingTesterNameAndSyncedStoreIsSeparate() throws {
        let body = FeatureBerryReachedRequest(
            appShortName: "app", codeword: "timber-bamboo", vendorId: "vendor", testerName: nil,
            reachedAt: "2026-12-01T13:14:41Z")
        let json = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any])
        #expect(json["codeword"] as? String == "timber-bamboo")
        #expect(json["reachedAt"] as? String == "2026-12-01T13:14:41Z")
        #expect(json["testerName"] == nil)

        let suite = "FeatureBoardTests.synced.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = URL(string: "https://example.com")!
        let reached = ReachedFeatures(appShortName: "app", baseURL: url, vendorId: "v", defaults: defaults)
        let synced = ReachedFeatures(
            appShortName: "app", baseURL: url, vendorId: "v", defaults: defaults,
            namespace: "featureberry.reachedSynced")
        reached.setReached(true, for: "a")
        #expect(reached.codewords == ["a"])
        #expect(synced.codewords.isEmpty)
    }

    @Test func reachedFeaturesCanBeChangedAndAreScopedToTesterAndApp() throws {
        let suiteName = "FeatureBoardTests.reached.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let url = try #require(URL(string: "https://example.com"))
        let store = ReachedFeatures(appShortName: "app", baseURL: url, vendorId: "tester", defaults: defaults)
        let otherTester = ReachedFeatures(appShortName: "app", baseURL: url, vendorId: "other", defaults: defaults)
        let otherApp = ReachedFeatures(appShortName: "other", baseURL: url, vendorId: "tester", defaults: defaults)
        #expect(store.codewords.isEmpty)
        store.setReached(true, for: "feature")
        #expect(store.codewords == ["feature"])
        #expect(otherTester.codewords.isEmpty)
        #expect(otherApp.codewords.isEmpty)
        store.setReached(false, for: "feature")
        #expect(store.codewords.isEmpty)
    }

    @Test func submittedFeatureFeedbackIsScopedAndRestorable() throws {
        let suiteName = "FeatureBoardTests.feedback.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let url = try #require(URL(string: "https://example.com"))
        let store = SubmittedFeatureFeedback(
            appShortName: "app", baseURL: url, vendorId: "tester", defaults: defaults)
        let otherTester = SubmittedFeatureFeedback(
            appShortName: "app", baseURL: url, vendorId: "other", defaults: defaults)

        #expect(store.feedback(for: "prairie-bison") == nil)
        store.setFeedback("The new flow feels much faster", for: "prairie-bison")
        #expect(store.feedback(for: "prairie-bison") == "The new flow feels much faster")
        #expect(otherTester.feedback(for: "prairie-bison") == nil)
        #expect(store.feedback(for: "other-feature") == nil)
    }

    @Test func feedbackRequiresReachUnlessRecoveringRecording() {
        #expect(!BoardFeedbackAccess.canSubmit(hasReached: false, recoveringRecording: false))
        #expect(BoardFeedbackAccess.canSubmit(hasReached: true, recoveringRecording: false))
        #expect(BoardFeedbackAccess.canSubmit(hasReached: false, recoveringRecording: true))
    }

    @Test func testerNamesEndInTheLastFourVendorIDDigitsAndKeepThemWhenRotated() {
        let vendorIdentifier = "1234-ABCD-5678-90EF"
        let suffix = "7890"
        var previous = BoardTesterName.generate(vendorIdentifier: vendorIdentifier)
        for _ in 0..<100 {
            #expect(previous.hasSuffix(suffix))
            let name = String(previous.dropLast(suffix.count))
            #expect(BoardTesterName.adjectives.contains { adjective in
                BoardTesterName.animals.contains { name == adjective + $0 }
            })
            let next = BoardTesterName.generate(excluding: previous, vendorIdentifier: vendorIdentifier)
            #expect(next != previous)
            #expect(next.hasSuffix(suffix))
            previous = next
        }
    }

    @Test func savedTesterNamesGainOrUpdateTheirVendorIDSuffix() {
        let vendorIdentifier = "1234-ABCD-5678-90EF"

        #expect(BoardTesterName.addingVendorSuffix(to: "BlueMonkey", vendorIdentifier: vendorIdentifier)
            == "BlueMonkey7890")
        #expect(BoardTesterName.addingVendorSuffix(to: "BlueMonkey7890", vendorIdentifier: vendorIdentifier)
            == "BlueMonkey7890")
        #expect(BoardTesterName.addingVendorSuffix(to: "BlueMonkey1234", vendorIdentifier: vendorIdentifier)
            == "BlueMonkey7890")
        #expect(BoardTesterName.addingVendorSuffix(to: "BlueMonkey", vendorIdentifier: nil) == "BlueMonkey")
    }

    @Test func roadmapRequestUsesAppShortNameAndApiKeyQueryParameters() throws {
        let client = FeatureBoardClient(configuration: .init(
            appShortName: "StepDog",
            apiKey: "key & value",
            baseURL: URL(string: "https://portal.featureberry.com")!))

        let request = try client.makeFeaturesRequest()
        let url = try #require(request.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))

        #expect(request.httpMethod == "GET")
        #expect(components.path == "/api/sdk/roadmap/features")
        #expect(components.queryItems?.first(where: { $0.name == "appShortName" })?.value == "StepDog")
        #expect(components.queryItems?.first(where: { $0.name == "appId" }) == nil)
        #expect(components.queryItems?.first(where: { $0.name == "apiKey" })?.value == "key & value")
        #expect(components.queryItems?.first(where: { $0.name == "email" }) == nil)
    }

    @Test func identityRequestsRequireHTTPSAndRoadmapIncludesIdentity() throws {
        let identity = FeatureBerryUserIdentity(vendorId: "vendor-1", testerName: "HappyBunny9012")
        let secure = FeatureBoardClient(configuration: .init(
            appShortName: "app", apiKey: "key", baseURL: URL(string: "https://example.com")!))
        let request = try secure.makeFeaturesRequest(identity: identity)
        #expect(request.value(forHTTPHeaderField: "X-FeatureBerry-Vendor-Id") == identity.vendorId)
        #expect(request.value(forHTTPHeaderField: "X-FeatureBerry-Tester-Name") == identity.testerName)
        let anonymous = try secure.makeFeaturesRequest()
        #expect(anonymous.value(forHTTPHeaderField: "X-FeatureBerry-Vendor-Id") == nil)
        let insecure = FeatureBoardClient(configuration: .init(
            appShortName: "app", apiKey: "key", baseURL: URL(string: "http://example.com")!))
        #expect(throws: FeatureBerryError.invalidURL) { try insecure.makeFeaturesRequest(identity: identity) }
        #expect(throws: FeatureBerryError.invalidURL) { try insecure.makeVoteRequest(identity: identity, codeword: "x") }
        let suggestion = FeatureBerryFeatureSuggestion(
            appShortName: "app", title: "Feature")
        #expect(throws: FeatureBerryError.invalidURL) { try insecure.makeSuggestionRequest(suggestion) }
    }

    @Test func suggestionRequestEncodesRequiredPayload() throws {
        let client = FeatureBoardClient(configuration: .init(
            appShortName: "StepDog",
            apiKey: "sdk-key",
            baseURL: URL(string: "https://portal.featureberry.com")!))
        let request = try client.makeSuggestionRequest(FeatureBerryFeatureSuggestion(
            appShortName: "StepDog",
            title: "Dark mode",
            description: "Use a dark theme"))
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])

        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/api/sdk/v1/submissions/features")
        #expect(request.value(forHTTPHeaderField: "X-Api-Key") == "sdk-key")
        #expect(json["appShortName"] as? String == "StepDog")
        #expect(json["appId"] == nil)
        #expect(json["apiKey"] == nil)
        #expect(json["email"] == nil)
        #expect(json["vendorId"] == nil)
        #expect(json["testerName"] == nil)
        #expect(json["title"] as? String == "Dark mode")
        #expect(json["featureName"] == nil)
        #expect(json["isBug"] == nil)
        #expect(json["description"] as? String == "Use a dark theme")
    }

    @Test func suggestionRequestOmitsEmptyOptionalDescription() throws {
        let client = FeatureBoardClient(configuration: .init(
            appShortName: "StepDog",
            apiKey: "sdk-key",
            baseURL: URL(string: "https://portal.featureberry.com")!))
        let request = try client.makeSuggestionRequest(FeatureBerryFeatureSuggestion(
            appShortName: "StepDog",
            title: "Dark mode"))
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])

        #expect(json["description"] == nil)
        #expect(json["isBug"] == nil)
    }

    @Test func voteRequestPostsCodewordAndVendorIdentityToV1Endpoint() throws {
        let client = FeatureBoardClient(configuration: .init(
            appShortName: "StepDog",
            apiKey: "sdk-key",
            baseURL: URL(string: "https://portal.featureberry.com")!))
        let identity = FeatureBerryUserIdentity(vendorId: "vendor-1", testerName: "HappyBunny9012")
        let request = try client.makeVoteRequest(identity: identity, codeword: "dark-mode")
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: String])

        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/api/sdk/v1/feature-votes")
        #expect(request.value(forHTTPHeaderField: "X-Api-Key") == "sdk-key")
        #expect(json["codeword"] == "dark-mode")
        #expect(json["vendorId"] == nil)
        #expect(json["testerName"] == nil)
        #expect(json["email"] == nil)
    }

    @Test func voteRequestRejectsMissingCodeword() {
        let client = FeatureBoardClient(configuration: .init(
            appShortName: "StepDog",
            apiKey: "sdk-key",
            baseURL: URL(string: "https://portal.featureberry.com")!))

        #expect(throws: FeatureBerryError.invalidURL) {
            try client.makeVoteRequest(
                identity: FeatureBerryUserIdentity(vendorId: "vendor-1", testerName: "Tester1234"), codeword: " \n")
        }
    }

    @Test func roadmapDecodesFeatureAndProfileLinks() throws {
        let json = """
        {
          "features": [{
            "id": 42,
            "title": "Dark mode",
            "description": "A dark theme",
            "status": "Backlog",
            "horizon": "UpNext",
            "priority": 2,
            "voteCount": 3,
            "codeword": "dark-mode",
            "hasVoted": true,
            "links": {
              "FeatureDetail": "https://portal.featureberry.com/features/42",
              "Vote": "https://portal.featureberry.com/api/sdk/feature/42/vote"
            }
          }],
          "links": {"ProfileURL": "https://portal.featureberry.com/profile"}
        }
        """
        let response = try JSONDecoder().decode(FeatureBerryRoadmapResponse.self, from: Data(json.utf8))

        #expect(response.features.count == 1)
        #expect(response.features[0].title == "Dark mode")
        #expect(response.features[0].voteCount == 3)
        #expect(response.features[0].codeword == "dark-mode")
        #expect(response.features[0].hasVoted)
        #expect(response.features[0].detailURL == "https://portal.featureberry.com/features/42")
        #expect(response.features[0].voteURL == "https://portal.featureberry.com/api/sdk/feature/42/vote")
        #expect(response.profileURL == "https://portal.featureberry.com/profile")
    }

    @Test func roadmapDecodesBuildBuggyResponse() throws {
        let json = """
        {
          "appId": 1,
          "appName": "StepDog",
          "profileUrl": "https://portal.featureberry.com/profile",
          "features": [{
            "id": 42,
            "title": "Share buttons",
            "description": "Share",
            "Codeword": "share-buttons",
            "priority": 2,
            "status": 2,
            "statusLabel": "Done",
            "horizon": 3,
            "voteCount": 5,
            "featureDetailURL": "https://portal.featureberry.com/feature/42",
            "profileURL": "https://portal.featureberry.com/profile"
          }]
        }
        """
        let response = try JSONDecoder().decode(FeatureBerryRoadmapResponse.self, from: Data(json.utf8))
        let feature = try #require(response.features.first)
        #expect(feature.status == "Done")
        #expect(feature.horizon == "Shipped")
        #expect(feature.isClosed)
        #expect(feature.codeword == "share-buttons")
        #expect(feature.detailURL == "https://portal.featureberry.com/feature/42")
        #expect(response.profileURL == "https://portal.featureberry.com/profile")
        #expect(feature.voteURL == nil)
    }

    @Test(arguments: [
        (0, "Future"), (1, "UpNext"), (2, "InProgress"), (3, "Shipped"), (4, "Testing")
    ])
    func roadmapDecodesNumericHorizons(value: Int, expected: String) throws {
        let json = #"{"id":1,"title":"Feature","status":0,"horizon":\#(value)}"#
        let feature = try JSONDecoder().decode(FeatureBerryRoadmapFeature.self, from: Data(json.utf8))
        #expect(feature.horizon == expected)
        #expect(feature.isClosed == (value == 3))
        #expect(feature.boardTab == (value == 4 ? .testing : value == 3 ? .closed : .open))
    }

    @Test(arguments: [
        (#"{"id":1,"title":"Feature","status":"Done","horizon":"Testing"}"#, FeatureBoardTab.testing),
        (#"{"id":1,"title":"Feature","status":"Done"}"#, FeatureBoardTab.closed),
        (#"{"id":1,"title":"Feature","status":"Backlog"}"#, FeatureBoardTab.open),
        (#"{"id":1,"title":"Feature","horizon":" testing "}"#, FeatureBoardTab.testing)
    ])
    func boardTabsClassifyFeatures(json: String, expected: FeatureBoardTab) throws {
        let feature = try JSONDecoder().decode(FeatureBerryRoadmapFeature.self, from: Data(json.utf8))
        #expect(feature.boardTab == expected)
    }

    @Test func boardRecordingContextRestoresFeatureFeedback() throws {
        var context = BoardRecordingContext(
            appShortName: "StepDog", baseURL: URL(string: "https://portal.featureberry.com")!,
            codeword: "dark-mode", email: "tester@example.com", feedback: "The screen flickers")
        context.testRecordId = 42
        context.featureId = 7
        context.featureTitle = "Dark mode"
        let restored = try JSONDecoder().decode(
            BoardRecordingContext.self, from: JSONEncoder().encode(context))
        let client = FeatureBerryClient(configuration: .init(apiKey: "sdk-key", baseURL: restored.baseURL))
        let identity = FeatureBerryUserIdentity(vendorId: "vendor-1", testerName: "HappyBunny9012")
        let request = try client.makeResultRequest(restored.result(identity: identity))
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(restored.appShortName == "StepDog")
        #expect(restored.testRecordId == 42)
        #expect(restored.featureId == 7)
        #expect(restored.featureTitle == "Dark mode")
        #expect(request.url?.path == "/api/sdk/v1/tests/results")
        #expect(json["appShortName"] as? String == "StepDog")
        #expect(json["codeword"] as? String == "dark-mode")
        #expect(json["testerEmail"] == nil)
        #expect(json["vendorId"] as? String == "vendor-1")
        #expect(json["feedback"] as? String == "Testing as HappyBunny9012\n\nThe screen flickers")
        #expect(json["checkedItems"] == nil)
        #expect(json["testType"] == nil)
    }

    @Test func boardRecordingContextDecodesOlderSessions() throws {
        let json = #"{"appShortName":"StepDog","baseURL":"https://portal.featureberry.com","codeword":"dark-mode","email":"","feedback":"draft"}"#
        let context = try JSONDecoder().decode(BoardRecordingContext.self, from: Data(json.utf8))
        #expect(context.featureId == nil)
        #expect(context.featureTitle == nil)
        #expect(context.testRecordId == nil)
        #expect(context.feedback == "draft")
        let fallback = FeatureBerryRoadmapFeature(pendingRecording: context)
        #expect(fallback.title == "dark-mode")
        #expect(fallback.codeword == "dark-mode")
        #expect(fallback.boardTab == .testing)
    }

    @Test func testedFeaturesPersistAndAreScopedToTesterAndApp() throws {
        let suite = "FeatureBoardTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = URL(string: "https://portal.featureberry.com")!
        let store = TestedFeatures(appShortName: "StepDog", baseURL: url, vendorId: "tester", defaults: defaults)
        #expect(store.codewords.isEmpty)
        store.markTested("dark-mode")
        store.markTested("share")
        #expect(store.codewords == ["dark-mode", "share"])
        #expect(TestedFeatures(appShortName: "StepDog", baseURL: url, vendorId: "other", defaults: defaults).codewords.isEmpty)
        #expect(TestedFeatures(appShortName: "Other", baseURL: url, vendorId: "tester", defaults: defaults).codewords.isEmpty)
        #expect(TestedFeatures(appShortName: "StepDog", baseURL: URL(string: "https://other.example")!, vendorId: "tester", defaults: defaults).codewords.isEmpty)
    }

    @Test func legacyProgressMigratesOnceToVendorIdentity() throws {
        let suite = "FeatureBoardTests.migration.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = URL(string: "https://example.com")!
        let identity = FeatureBerryUserIdentity(vendorId: "vendor", testerName: "HappyBunny1234")
        defaults.set("OldName1234", forKey: "featureberry.testerName.app")
        defaults.set("old@example.com", forKey: "featureberry.email.app")
        let standardReached = ReachedFeatures(
            appShortName: "app", baseURL: url, vendorId: identity.vendorId)
        standardReached.setReached(true, for: "legacy-standard")
        defer { standardReached.setReached(false, for: "legacy-standard") }
        ReachedFeatures(appShortName: "app", baseURL: url, vendorId: "OldName1234", defaults: defaults)
            .setReached(true, for: "reached")
        TestedFeatures(appShortName: "app", baseURL: url, vendorId: "old@example.com", defaults: defaults)
            .markTested("tested")
        let reached = ReachedFeatures(appShortName: "app", baseURL: url, vendorId: identity.vendorId, defaults: defaults)
        let tested = TestedFeatures(appShortName: "app", baseURL: url, vendorId: identity.vendorId, defaults: defaults)
        try FeatureBoardProgressMigration.migrate(appShortName: "app", baseURL: url, identity: identity, defaults: defaults)
        #expect(reached.codewords.contains("reached"))
        #expect(reached.codewords.contains("legacy-standard"))
        #expect(tested.codewords == ["tested"])
        reached.setReached(false, for: "reached")
        reached.setReached(false, for: "legacy-standard")
        try FeatureBoardProgressMigration.migrate(appShortName: "app", baseURL: url, identity: identity, defaults: defaults)
        #expect(reached.codewords.isEmpty)
    }

    @Test(arguments: [(0.0, "0:00"), (9.9, "0:09"), (60.0, "1:00"), (125.0, "2:05"), (-1.0, "0:00"), (Double.nan, "0:00")])
    func recordingDurationIsFormattedAsMinutesAndSeconds(seconds: Double, expected: String) {
        #expect(RecordingLimits.formattedDuration(seconds) == expected)
    }

    @Test func boardFeedbackIncludesTesterNameAfterRecordingRecovery() throws {
        let context = BoardRecordingContext(
            appShortName: "StepDog", baseURL: URL(string: "https://portal.featureberry.com")!,
            codeword: "dark-mode", email: "tester@example.com", feedback: "The screen flickers",
            testerName: "HappyBunny")
        var restored = try JSONDecoder().decode(
            BoardRecordingContext.self, from: JSONEncoder().encode(context))
        let client = FeatureBerryClient(configuration: .init(apiKey: "sdk-key", baseURL: restored.baseURL))
        let identity = FeatureBerryUserIdentity(
            vendorId: "12345678-1234-1234-1234-123456789012", testerName: "NewName9012")
        for result in [context.result(identity: identity), restored.result(identity: identity)] {
            let request = try client.makeResultRequest(result)
            let body = try #require(request.httpBody)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["testerEmail"] == nil)
            #expect(json["vendorId"] as? String == identity.vendorId)
            #expect(json["testerName"] as? String == "HappyBunny9012")
            #expect(json["feedback"] as? String == "Testing as HappyBunny9012\n\nThe screen flickers")
        }
        restored.feedback = "Updated after recording"
        #expect(restored.result(identity: identity).feedback == "Testing as HappyBunny9012\n\nUpdated after recording")
    }

    @Test func oldBoardRecordingContextDecodesWithoutTesterName() throws {
        let json = """
        {"appShortName":"StepDog","baseURL":"https://portal.featureberry.com",
        "codeword":"dark-mode","email":"","feedback":"Feedback"}
        """
        let context = try JSONDecoder().decode(BoardRecordingContext.self, from: Data(json.utf8))
        #expect(context.testerName == nil)
        let identity = FeatureBerryUserIdentity(vendorId: "vendor-1", testerName: "NewName1234")
        #expect(context.result(identity: identity).feedback == "Testing as NewName1234\n\nFeedback")
    }

    @Test func recoveredRecordingWithoutNameUsesRecordedVendorSuffix() {
        let context = BoardRecordingContext(
            appShortName: "app", baseURL: URL(string: "https://example.com")!,
            codeword: "feature", email: "", feedback: "Feedback",
            vendorId: "12345678-1234-1234-1234-123456789012")
        let current = FeatureBerryUserIdentity(
            vendorId: "12345678-1234-1234-1234-123456785678", testerName: "NewName5678")
        let result = context.result(identity: current)
        #expect(result.vendorId == context.vendorId)
        #expect(result.testerName == "NewName9012")
    }

    @Test func roadmapRejectsUnknownNumericStatus() {
        let json = #"{"id":1,"title":"Feature","status":9}"#
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(FeatureBerryRoadmapFeature.self, from: Data(json.utf8))
        }
    }

    @Test func roadmapDecodesDirectLinksAndDoneWithoutHorizon() throws {
        let json = """
        {"features":[{"id":1,"title":"Feature","status":"Done","horizon":null,
        "featureDetailUrl":"/feature/1"}],"profileURL":"/profile"}
        """
        let response = try JSONDecoder().decode(FeatureBerryRoadmapResponse.self, from: Data(json.utf8))
        let feature = try #require(response.features.first)
        #expect(feature.isClosed)
        #expect(feature.detailURL == "/feature/1")
        #expect(response.profileURL == "/profile")
    }
}
