import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import FeatureBerrySDK
#if canImport(UIKit) && canImport(ReplayKit)
import UIKit
#endif

private final class NotificationCounter: @unchecked Sendable {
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

private final class FeatureFlagsMockProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let isFlagsRequest = request.url?.path == "/api/sdk/v1/flags"
        let isFailure = request.url?.host == "failure.example"
        let hasAPIKey = request.value(forHTTPHeaderField: "X-Api-Key") == "sdk-key"
        let hasNoQuery = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.query } == nil
        let statusCode = isFlagsRequest
            ? (isFailure ? 503 : (hasAPIKey && hasNoQuery ? 200 : 400))
            : 404
        let body = statusCode == 200
            ? #"{"flags":{"prairie-bison":"Shipped","testing-bison":"Testing"}}"#
            : #"{"error":"unavailable","message":"Flag service unavailable."}"#
        let response = HTTPURLResponse(
            url: request.url!, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite struct FeatureFlagClientTests {
    @Test func horizonRequestUsesCodewordQueryAndAPIKeyHeader() throws {
        let client = FeatureBerryFeatureClient(
            apiKey: "key & value",
            baseURL: URL(string: "https://portal.featureberry.com")!)

        let request = try client.makeHorizonRequest(codeword: "dark&mode")
        let components = try #require(request.url.flatMap {
            URLComponents(url: $0, resolvingAgainstBaseURL: false)
        })

        #expect(request.httpMethod == "GET")
        #expect(components.path == "/api/sdk/feature/horizon")
        #expect(components.queryItems?.first(where: { $0.name == "codeword" })?.value == "dark&mode")
        #expect(components.queryItems?.allSatisfy { $0.name != "apiKey" } == true)
        #expect(request.value(forHTTPHeaderField: "X-Api-Key") == "key & value")
    }

    @Test func featuresRequestUsesAPIKeyHeaderWithoutAppNameQuery() throws {
        let client = FeatureBerryFeatureClient(
            apiKey: "sdk-key",
            baseURL: URL(string: "https://portal.featureberry.com")!)

        let request = try client.makeFeaturesRequest()
        let components = try #require(request.url.flatMap {
            URLComponents(url: $0, resolvingAgainstBaseURL: false)
        })

        #expect(request.httpMethod == "GET")
        #expect(components.path == "/api/sdk/app/features")
        #expect(components.queryItems == nil)
        #expect(request.value(forHTTPHeaderField: "X-Api-Key") == "sdk-key")
    }

    @Test func featureFlagRequestsRequireHttps() {
        let client = FeatureBerryFeatureClient(
            apiKey: "sdk-key",
            baseURL: URL(string: "http://portal.featureberry.com")!)

        #expect(throws: FeatureBerryError.invalidURL) {
            try client.makeHorizonRequest(codeword: "dark-mode")
        }
        #expect(throws: FeatureBerryError.invalidURL) {
            try client.makeFeaturesRequest()
        }
    }

    @Test(arguments: [
        (#""Testing""#, FeatureBerryHorizon.testing),
        (#"{"horizon":"Shipped"}"#, FeatureBerryHorizon.shipped),
        (#"{"status":"UpNext"}"#, FeatureBerryHorizon.upNext)
    ])
    func decodesHorizonResponses(json: String, expected: FeatureBerryHorizon) throws {
        let response = try JSONDecoder().decode(FeatureBerryHorizonResponse.self, from: Data(json.utf8))
        #expect(response.horizon == expected)
    }

    @Test func decodesFeatureListsAsArrayOrEnvelope() throws {
        let array = Data(#"[{"id":7,"title":"Dark mode","codeword":"dark-mode"}]"#.utf8)
        let envelope = Data(#"{"features":[{"id":7,"title":"Dark mode","codeword":"dark-mode"}]}"#.utf8)

        for data in [array, envelope] {
            let response = try JSONDecoder().decode(FeatureBerryAppFeaturesResponse.self, from: data)
            #expect(response.features == [FeatureBerryAppFeature(id: 7, title: "Dark mode", codeword: "dark-mode")])
        }
    }

    @Test func flagRequestUsesVersionedFlagsEndpoint() throws {
        let client = FeatureBerryClient(configuration: FeatureBerryConfiguration(apiKey: "sdk-key"))
        let request = try client.makeRequest(method: "GET", path: "/flags")
        #expect(request.url?.path == "/api/sdk/v1/flags")
        #expect(request.value(forHTTPHeaderField: "X-Api-Key") == "sdk-key")
    }

    @Test func decodesFlagMapsAsEnvelopeOrDictionary() throws {
        let expected = ["prairie-bison": FeatureBerryHorizon.shipped]
        for data in [
            Data(#"{"flags":{"prairie-bison":"Shipped"}}"#.utf8),
            Data(#"{"prairie-bison":"Shipped"}"#.utf8)
        ] {
            #expect(try JSONDecoder().decode(FeatureBerryFlagsResponse.self, from: data).flags == expected)
        }
    }
}

@Suite(.serialized) @MainActor struct FeatureFlagEvaluationTests {
    @Test func appGroupReachedRecordsUseConfiguredDefaults() throws {
        let suiteName = "FeatureBerrySDKTests.reached.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let previousDefaults = FeatureBerry.flagDefaults
        defer {
            FeatureBerry.flagDefaults = previousDefaults
            defaults.removePersistentDomain(forName: suiteName)
        }

        FeatureBerry.configureFlagStorage(appGroupID: suiteName)
        let url = try #require(URL(string: "https://example.com"))
        let reached = ReachedFeatures(
            appIdentifier: "app", baseURL: url, vendorId: "tester",
            defaults: FeatureBerry.flagDefaults)
        reached.setReached(true, for: "prairie-bison")

        let boardRead = ReachedFeatures(
            appIdentifier: "app", baseURL: url, vendorId: "tester",
            defaults: FeatureBerry.flagDefaults)
        #expect(boardRead.codewords == ["prairie-bison"])
    }

    @Test func testingModeUsesConfiguredSharedDefaults() throws {
        let suiteName = "FeatureBerrySDKTests.userIsTesting.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let previousDefaults = FeatureBerry.flagDefaults
        defer {
            FeatureBerry.flagDefaults = previousDefaults
            defaults.removePersistentDomain(forName: suiteName)
        }

        FeatureBerry.configureFlagStorage(appGroupID: suiteName)
        FeatureBerry.userIsTesting = false
        #expect(!FeatureBerry.userIsTesting)

        FeatureBerry.userIsTesting = true
        #expect(FeatureBerry.userIsTesting)
        #expect(defaults.bool(forKey: FeatureBerry.userIsTestingDefaultsKey))

        defaults.set(false, forKey: FeatureBerry.userIsTestingDefaultsKey)
        #expect(!FeatureBerry.userIsTesting)
    }
    @Test func configuringPreservesTestingMode() {
        let previousClient = FeatureBerry.client
        FeatureBerry.userIsTesting = true
        defer {
            FeatureBerry.client = previousClient
            FeatureBerry.userIsTesting = false
        }
        FeatureBerry.configure(apiKey: "sdk-key")
        #expect(FeatureBerry.userIsTesting)
    }

    @Test func configuringWithApiKeyOnlyUsesSdkKeyConfiguration() {
        let previousClient = FeatureBerry.client
        let previousFlagClient = FeatureBerry.flagClient
        defer {
            FeatureBerry.client = previousClient
            FeatureBerry.flagClient = previousFlagClient
        }

        FeatureBerry.configure(apiKey: "sdk-key")
        #expect(FeatureBerry.client?.apiKey == "sdk-key")
        #expect(FeatureBerry.flagClient?.configuration.apiKey == "sdk-key")
        #expect(FeatureBerry.flagClient?.configuration.appShortName == nil)
    }

    @Test func configurationResponseResolvesAppAndRelease() throws {
        let data = Data(#"{"appShortName":"Walkies","releaseCodeword":"release-v2"}"#.utf8)
        let configuration = try JSONDecoder().decode(
            FeatureBerryRemoteAppConfiguration.self, from: data)
        #expect(configuration.appShortName == "Walkies")
        #expect(configuration.releaseCodeword == "release-v2")
        let keyOnly = try JSONDecoder().decode(
            FeatureBerryRemoteAppConfiguration.self, from: Data(#"{"releaseCodeword":"release-v2"}"#.utf8))
        #expect(keyOnly.appShortName == nil)
        #expect(keyOnly.releaseCodeword == "release-v2")
    }

    @Test func loadFlagsWaitsForServerAndPersistsTheMap() async throws {
        let suiteName = "FeatureBerrySDKTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let previousClient = FeatureBerry.flagClient
        let previousDefaults = FeatureBerry.flagDefaults
        let previousFlags = FeatureBerry.flags
        let previousError = FeatureBerry.flagsLoadError
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [FeatureFlagsMockProtocol.self]
        let session = URLSession(configuration: sessionConfiguration)
        let configuration = FeatureBerryConfiguration(
            apiKey: "sdk-key", baseURL: URL(string: "https://portal.example")!,
            appGroupID: suiteName, appShortName: "sample")
        #expect(configuration.appGroupID == suiteName)
        FeatureBerry.flagClient = FeatureBerryClient(configuration: configuration, session: session)
        FeatureBerry.flagDefaults = defaults
        FeatureBerry.flags = [:]
        FeatureBerry.userIsTesting = false
        defer {
            FeatureBerry.flagClient = previousClient
            FeatureBerry.flagDefaults = previousDefaults
            FeatureBerry.flags = previousFlags
            FeatureBerry.flagsLoadError = previousError
            defaults.removePersistentDomain(forName: suiteName)
        }

        let notifications = NotificationCounter()
        let observer = NotificationCenter.default.addObserver(
            forName: FeatureBerry.flagsDidUpdate, object: nil, queue: nil
        ) { _ in notifications.increment() }
        defer { NotificationCenter.default.removeObserver(observer) }

        await FeatureBerry.loadFlags()

        #expect(FeatureBerry.flags["prairie-bison"] == .shipped)
        #expect(FeatureBerry.Feature("prairie-bison").LiveOrUserIsTesting)
        #expect(!FeatureBerry.Feature("testing-bison").LiveOrUserIsTesting)
        FeatureBerry.userIsTesting = true
        #expect(FeatureBerry.Feature("testing-bison").LiveOrUserIsTesting)
        #expect(defaults.dictionary(forKey: "com.featureberry.sdk.flags") as? [String: String]
            == ["prairie-bison": "Shipped", "testing-bison": "Testing"])
        #expect(notifications.count == 1)
        #expect(FeatureBerry.flagsLoadError.map { _ in true } == nil)
    }

    @Test func flagReadsRestorePersistedMapBeforeNetworkResponse() throws {
        let suiteName = "FeatureBerrySDKTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let previousDefaults = FeatureBerry.flagDefaults
        let previousFlags = FeatureBerry.flags
        FeatureBerry.flagDefaults = defaults
        FeatureBerry.flags = [:]
        defaults.set(["restored": "Shipped"], forKey: "com.featureberry.sdk.flags")
        FeatureBerry.configureFlagStorage(appGroupID: suiteName)
        defer {
            FeatureBerry.flagDefaults = previousDefaults
            FeatureBerry.flags = previousFlags
            defaults.removePersistentDomain(forName: suiteName)
        }

        #expect(FeatureBerry.Feature("restored").LiveOrUserIsTesting)
    }

    @Test func failedFlagLoadKeepsCachedValues() async throws {
        let previousClient = FeatureBerry.flagClient
        let previousFlags = FeatureBerry.flags
        let previousError = FeatureBerry.flagsLoadError
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [FeatureFlagsMockProtocol.self]
        let session = URLSession(configuration: sessionConfiguration)
        FeatureBerry.flagClient = FeatureBerryClient(configuration: FeatureBerryConfiguration(
            apiKey: "sdk-key", baseURL: URL(string: "https://failure.example")!,
            appShortName: "sample"), session: session)
        FeatureBerry.flags = ["cached": .shipped]
        FeatureBerry.flagsLoadError = nil
        defer {
            FeatureBerry.flagClient = previousClient
            FeatureBerry.flags = previousFlags
            FeatureBerry.flagsLoadError = previousError
        }

        await FeatureBerry.loadFlags()

        #expect(FeatureBerry.flags == ["cached": .shipped])
        #expect(FeatureBerry.flagsLoadError != nil)
    }

    #if canImport(UIKit) && canImport(ReplayKit)
    @Test func startingConfiguredSessionPreservesTestingMode() {
        FeatureBerry.onUserIsTestingChanged = nil
        FeatureBerry.userIsTesting = false
        var changes: [Bool] = []
        FeatureBerry.onUserIsTestingChanged = { changes.append($0) }
        defer {
            FeatureBerry.onUserIsTestingChanged = nil
            FeatureBerry.userIsTesting = false
        }

        let manager = FeatureBerrySessionManager()
        manager.startSession(presentingFrom: UIViewController())
        #expect(!FeatureBerry.userIsTesting)

        manager.configure(apiKey: "sdk-key", testType: .feature, codeword: "test", checklistItems: [])
        manager.startSession(presentingFrom: UIViewController())
        #expect(!FeatureBerry.userIsTesting)
        #expect(changes.isEmpty)
    }
    #endif

    @Test func liveFlagsPassOnlyForShippedFeatures() {
        FeatureBerry.cacheHorizon(.shipped, for: "live")
        FeatureBerry.cacheHorizon(.testing, for: "testing")
        FeatureBerry.userIsTesting = false

        #expect(FeatureBerry.Feature("live").Live)
        #expect(!FeatureBerry.Feature("testing").Live)
    }

    @Test func testingFlagsPassOnlyForTestingFeaturesWhenUserOptedIn() {
        FeatureBerry.cacheHorizon(.testing, for: "testing")
        FeatureBerry.userIsTesting = false
        #expect(!FeatureBerry.Feature("testing").Testing)

        FeatureBerry.userIsTesting = true
        #expect(FeatureBerry.Feature("testing").Testing)

        FeatureBerry.cacheHorizon(.shipped, for: "shipped")
        #expect(!FeatureBerry.Feature("shipped").Testing)
        FeatureBerry.userIsTesting = false
    }

    @Test func onlyTestingPropertyEvaluationMarksAFeatureReached() throws {
        let suiteName = "FeatureBerrySDKTests.reachedEvaluation.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let url = try #require(URL(string: "https://portal.example"))
        let previousClient = FeatureBerry.client
        let previousDefaults = FeatureBerry.flagDefaults
        let previousFlags = FeatureBerry.flags
        let previousUserIsTesting = FeatureBerry.userIsTesting
        defer {
            FeatureBerry.client = previousClient
            FeatureBerry.flagDefaults = previousDefaults
            FeatureBerry.flags = previousFlags
            FeatureBerry.userIsTesting = previousUserIsTesting
            defaults.removePersistentDomain(forName: suiteName)
        }

        FeatureBerry.flagDefaults = defaults
        FeatureBerry.flags = [:]
        FeatureBerry.client = FeatureBerryFeatureClient(
            apiKey: "sdk-key", baseURL: url)
        FeatureBerry.cacheHorizon(.testing, for: "prairie-bison")
        FeatureBerry.cacheHorizon(.testing, for: "second-bison")
        FeatureBerry.userIsTesting = true

        #expect(FeatureBerry.Feature("prairie-bison").LiveOrUserIsTesting)
        #expect(!FeatureBerry.isLocallyReached(
            appIdentifier: "sdk-key", baseURL: url, codeword: "prairie-bison"))
        #expect(!FeatureBerry.isLocallyReached(
            appIdentifier: "sdk-key", baseURL: url, codeword: "second-bison"))

        #expect(FeatureBerry.Feature("prairie-bison").Testing)
        #expect(FeatureBerry.isLocallyReached(
            appIdentifier: "sdk-key", baseURL: url, codeword: "prairie-bison"))
        #expect(!FeatureBerry.isLocallyReached(
            appIdentifier: "sdk-key", baseURL: url, codeword: "second-bison"))
    }

    @Test func locallyReachedFlagsAreScopedToAppAndServer() throws {
        let url = try #require(URL(string: "https://example.com"))
        let otherURL = try #require(URL(string: "https://other.example"))
        let previous = FeatureBerry.locallyReachedCodewords
        FeatureBerry.locallyReachedCodewords = []
        defer { FeatureBerry.locallyReachedCodewords = previous }

        FeatureBerry.markLocallyReached(appIdentifier: "app", baseURL: url, codeword: "prairie-bison")

        #expect(FeatureBerry.isLocallyReached(appIdentifier: "app", baseURL: url, codeword: "prairie-bison"))
        #expect(!FeatureBerry.isLocallyReached(appIdentifier: "other", baseURL: url, codeword: "prairie-bison"))
        #expect(!FeatureBerry.isLocallyReached(appIdentifier: "app", baseURL: otherURL, codeword: "prairie-bison"))
    }

    @Test func liveOrUserIsTestingFlagsPassForLiveOrOptedInTestingFeatures() {
        FeatureBerry.cacheHorizon(.shipped, for: "live")
        FeatureBerry.cacheHorizon(.testing, for: "testing")
        FeatureBerry.cacheHorizon(.upNext, for: "up-next")
        defer { FeatureBerry.userIsTesting = false }

        FeatureBerry.userIsTesting = false
        #expect(FeatureBerry.Feature("live").LiveOrUserIsTesting)
        #expect(!FeatureBerry.Feature("testing").LiveOrUserIsTesting)
        #expect(!FeatureBerry.Feature("up-next").LiveOrUserIsTesting)

        FeatureBerry.userIsTesting = true
        #expect(FeatureBerry.Feature("live").LiveOrUserIsTesting)
        #expect(FeatureBerry.Feature("testing").LiveOrUserIsTesting)
        #expect(!FeatureBerry.Feature("up-next").LiveOrUserIsTesting)
    }

    @Test func testingModeChangesNotifyTheHostOncePerChange() {
        FeatureBerry.onUserIsTestingChanged = nil
        FeatureBerry.userIsTesting = false
        var changes: [Bool] = []
        let notifications = NotificationCounter()
        let observer = NotificationCenter.default.addObserver(
            forName: FeatureBerry.userIsTestingChangedNotification, object: nil, queue: nil
        ) { _ in
            notifications.increment()
        }
        FeatureBerry.onUserIsTestingChanged = { value in
            changes.append(value)
            #expect(FeatureBerry.userIsTesting == value)
            #expect(FeatureBerry.flagDefaults.bool(forKey: FeatureBerry.userIsTestingDefaultsKey) == value)
        }
        defer {
            FeatureBerry.onUserIsTestingChanged = nil
            NotificationCenter.default.removeObserver(observer)
            FeatureBerry.userIsTesting = false
        }

        FeatureBerry.userIsTesting = true
        #expect(FeatureBerry.isTestingSessionEnabled)
        FeatureBerry.userIsTesting = true
        FeatureBerry.userIsTesting = false
        #expect(!FeatureBerry.isTestingSessionEnabled)
        #expect(changes == [true, false])
        #expect(notifications.count == 2)
    }

    @Test func testingModeIsStoredAndRestoredFromUserDefaults() {
        let defaults = UserDefaults.standard
        let key = FeatureBerry.userIsTestingDefaultsKey
        let previousValue = defaults.object(forKey: key)
        let previousCallback = FeatureBerry.onUserIsTestingChanged
        FeatureBerry.onUserIsTestingChanged = nil
        defer {
            if let previousValue {
                defaults.set(previousValue, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
            FeatureBerry.onUserIsTestingChanged = previousCallback
        }

        defaults.removeObject(forKey: key)
        #expect(!FeatureBerry.userIsTesting)

        FeatureBerry.userIsTesting = true
        #expect(defaults.object(forKey: key) as? Bool == true)

        defaults.set(false, forKey: key)
        #expect(!FeatureBerry.userIsTesting)
        defaults.set(true, forKey: key)
        #expect(FeatureBerry.userIsTesting)

        FeatureBerry.userIsTesting = false
        #expect(defaults.object(forKey: key) as? Bool == false)
    }

    @Test func prefetchedFlagMapRemainsAvailableAfterHorizonCacheExpiry() {
        FeatureBerry.cacheHorizon(
            .shipped,
            for: "expired",
            fetchedAt: Date().addingTimeInterval(-FeatureBerry.horizonCacheDuration - 1))

        #expect(FeatureBerry.Feature("expired").Live)
    }

    @Test func refreshRequiresConfiguration() async {
        await #expect(throws: FeatureBerryError.featureFlagsNotConfigured) {
            try await FeatureBerry.refreshFeature(codeword: "unknown")
        }
        await #expect(throws: FeatureBerryError.featureFlagsNotConfigured) {
            try await FeatureBerry.refreshFeatures()
        }
    }
}

@Suite @MainActor struct WhatsNewVersionTests {
    @Test func checksWhenBundleVersionChanges() {
        #expect(FeatureBerry.shouldCheckWhatsNew(currentVersion: "2.0", lastVersion: "1.9"))
        #expect(FeatureBerry.shouldCheckWhatsNew(currentVersion: "2.0", lastVersion: nil))
    }

    @Test func skipsUnchangedOrMissingBundleVersions() {
        #expect(!FeatureBerry.shouldCheckWhatsNew(currentVersion: "2.0", lastVersion: "2.0"))
        #expect(!FeatureBerry.shouldCheckWhatsNew(currentVersion: nil, lastVersion: "2.0"))
        #expect(!FeatureBerry.shouldCheckWhatsNew(currentVersion: "  ", lastVersion: nil))
    }

    @Test func alwaysShowOverridesVersionChecks() {
        #expect(FeatureBerry.shouldCheckWhatsNew(
            currentVersion: "2.0", lastVersion: "2.0", alwaysShow: true))
        #expect(FeatureBerry.shouldCheckWhatsNew(
            currentVersion: nil, lastVersion: nil, alwaysShow: true))
    }

    @Test func readsAlwaysShowFromInfoDictionary() {
        #expect(FeatureBerry.shouldAlwaysShowWhatsNew(from: ["ShowWhatsNewAlways": 1]))
        #expect(!FeatureBerry.shouldAlwaysShowWhatsNew(from: ["ShowWhatsNewAlways": 0]))
        #expect(!FeatureBerry.shouldAlwaysShowWhatsNew(from: [:]))
        #expect(!FeatureBerry.shouldAlwaysShowWhatsNew(from: nil))
    }

    @Test func bundleVersionIncludesMarketingAndBuildVersions() {
        #expect(FeatureBerry.whatsNewVersion(from: [
            "CFBundleShortVersionString": "2.0",
            "CFBundleVersion": "42"
        ]) == "2.0+42")
        #expect(FeatureBerry.whatsNewVersion(from: ["CFBundleVersion": "42"]) == "42")
        #expect(FeatureBerry.whatsNewVersion(from: [:]) == nil)
    }
}
