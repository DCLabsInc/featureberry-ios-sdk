import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(UIKit)
import UIKit
#endif

public enum FeatureBerryHorizon: String, Decodable, Equatable, Sendable {
    case future = "Future"
    case upNext = "UpNext"
    case inProgress = "InProgress"
    case testing = "Testing"
    case shipped = "Shipped"
}

public struct FeatureBerryAppFeature: Decodable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let title: String
    public let codeword: String

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case codeword
    }

    public init(id: Int, title: String, codeword: String) {
        self.id = id
        self.title = title
        self.codeword = codeword
    }
}

public struct FeatureBerryWhatsNew: Equatable, Sendable {
    public let newFeatures: [FeatureBerryAppFeature]
    public let testFeatures: [FeatureBerryAppFeature]
    public let releaseHorizon: FeatureBerryHorizon?
}

struct FeatureBerryHorizonResponse: Decodable {
    let horizon: FeatureBerryHorizon

    private enum CodingKeys: String, CodingKey {
        case horizon
        case status
    }

    init(from decoder: Decoder) throws {
        if let value = try? decoder.singleValueContainer().decode(FeatureBerryHorizon.self) {
            horizon = value
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        horizon = try container.decodeIfPresent(FeatureBerryHorizon.self, forKey: .horizon)
            ?? container.decode(FeatureBerryHorizon.self, forKey: .status)
    }
}

struct FeatureBerryAppFeaturesResponse: Decodable {
    let features: [FeatureBerryAppFeature]

    private enum CodingKeys: String, CodingKey {
        case features
    }

    init(from decoder: Decoder) throws {
        if let values = try? decoder.singleValueContainer().decode([FeatureBerryAppFeature].self) {
            features = values
        } else {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            features = try container.decode([FeatureBerryAppFeature].self, forKey: .features)
        }
    }
}

struct FeatureBerryFlagsResponse: Decodable, Sendable {
    let flags: [String: FeatureBerryHorizon]

    private enum CodingKeys: String, CodingKey {
        case flags
    }

    init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self),
           let values = try? container.decode([String: FeatureBerryHorizon].self, forKey: .flags) {
            flags = values
        } else {
            flags = try decoder.singleValueContainer().decode([String: FeatureBerryHorizon].self)
        }
    }
}

struct FeatureBerryFeatureClient: Sendable {
    let apiKey: String
    let appShortName: String
    let baseURL: URL
    private let session: URLSession

    init(
        apiKey: String,
        appShortName: String? = nil,
        baseURL: URL = FeatureBerryConfiguration.defaultBaseURL,
        session: URLSession = .shared
    ) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.appShortName = appShortName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.baseURL = baseURL
        self.session = session
    }

    func makeHorizonRequest(codeword: String) throws -> URLRequest {
        try makeRequest(path: "/api/sdk/feature/horizon", query: [
            URLQueryItem(name: "codeword", value: codeword),
            URLQueryItem(name: "apiKey", value: apiKey)
        ])
    }

    func makeFeaturesRequest() throws -> URLRequest {
        var query = [URLQueryItem(name: "apiKey", value: apiKey)]
        if !appShortName.isEmpty {
            query.append(URLQueryItem(name: "appShortName", value: appShortName))
        }
        return try makeRequest(path: "/api/sdk/app/features", query: query)
    }

    func fetchConfiguration() async throws -> FeatureBerryRemoteAppConfiguration {
        let infoDictionary = Bundle.main.infoDictionary
        let version = (infoDictionary?["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let build = (infoDictionary?["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var request = try makeRequest(path: "/api/sdk/v1/configuration", query: [])
        request.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
        if let version, !version.isEmpty { request.setValue(version, forHTTPHeaderField: "X-App-Version") }
        if let build, !build.isEmpty { request.setValue(build, forHTTPHeaderField: "X-App-Build") }
        let (data, response) = try await session.data(for: request)
        try Self.validate(response: response, data: data)
        return try JSONDecoder().decode(FeatureBerryRemoteAppConfiguration.self, from: data)
    }

    func fetchHorizon(codeword: String) async throws -> FeatureBerryHorizon {
        let (data, response) = try await session.data(for: makeHorizonRequest(codeword: codeword))
        try Self.validate(response: response, data: data)
        return try JSONDecoder().decode(FeatureBerryHorizonResponse.self, from: data).horizon
    }

    func fetchFeatures() async throws -> [FeatureBerryAppFeature] {
        let (data, response) = try await session.data(for: makeFeaturesRequest())
        try Self.validate(response: response, data: data)
        return try JSONDecoder().decode(FeatureBerryAppFeaturesResponse.self, from: data).features
    }

    func fetchWhatsNew(releaseCodeword: String? = nil) async throws -> FeatureBerryWhatsNew {
        let features = try await fetchFeatures()
        let codewords = Set(features.map(\.codeword))
        let horizons = try await withThrowingTaskGroup(of: (String, FeatureBerryHorizon).self) { group in
            for codeword in codewords {
                group.addTask {
                    (codeword, try await fetchHorizon(codeword: codeword))
                }
            }
            var values: [String: FeatureBerryHorizon] = [:]
            for try await (codeword, horizon) in group {
                values[codeword] = horizon
            }
            return values
        }
        let releaseHorizon: FeatureBerryHorizon?
        if let releaseCodeword,
           !releaseCodeword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let horizon = horizons[releaseCodeword] {
                releaseHorizon = horizon
            } else {
                releaseHorizon = try? await fetchHorizon(codeword: releaseCodeword)
            }
        } else {
            releaseHorizon = nil
        }

        return FeatureBerryWhatsNew(
            newFeatures: features.filter { horizons[$0.codeword] == .shipped },
            testFeatures: features.filter { horizons[$0.codeword] == .testing },
            releaseHorizon: releaseHorizon)
    }

    private func makeRequest(path: String, query: [URLQueryItem]) throws -> URLRequest {
        guard baseURL.scheme?.lowercased() == "https" else {
            throw FeatureBerryError.invalidURL
        }
        guard !apiKey.isEmpty, !apiKey.hasPrefix("$(") else {
            throw FeatureBerryError.invalidSDKKey
        }
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw FeatureBerryError.invalidURL
        }
        components.path = path
        components.queryItems = query
        guard let url = components.url else { throw FeatureBerryError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private static func validate(response: URLResponse, data: Data) throws {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw FeatureBerryError.make(statusCode: http.statusCode, responseBody: data)
        }
    }
}

struct FeatureBerryRemoteAppConfiguration: Decodable, Sendable {
    let appShortName: String
    let releaseCodeword: String?
}

@MainActor
public enum FeatureBerry {
    private struct CachedHorizon {
        let value: FeatureBerryHorizon
        let fetchedAt: Date
    }

    private struct CachedFeatures {
        let value: [FeatureBerryAppFeature]
        let fetchedAt: Date
    }

    public static let horizonCacheDuration: TimeInterval = 7 * 60
    public static let featuresCacheDuration: TimeInterval = 12 * 60
    private static let whatsNewVersionDefaultsKey = "com.featureberry.sdk.whatsNewVersion"
    private static let whatsNewPresentationDefaultsKey = "com.featureberry.sdk.whatsNewPresentedVersion"
    private static let flagsDefaultsKey = "com.featureberry.sdk.flags"
    static let userIsTestingDefaultsKey = "com.featureberry.sdk.userIsTesting"
    static let configurationChangedNotification = Notification.Name("FeatureBerry.configurationChanged")

    nonisolated(unsafe) static var client: FeatureBerryFeatureClient?
    static var flagClient: FeatureBerryClient? {
        didSet {
            flagsLoadTask?.cancel()
            flagsLoadTask = nil
            flagsLoadGeneration += 1
        }
    }
    static var flagDefaults = UserDefaults.standard
    private static var horizons: [String: CachedHorizon] = [:]
    private static var pendingHorizonRequests = Set<String>()
    static var handledReached = Set<String>()
    private static var features: CachedFeatures?
    private static var isFetchingWhatsNewData = false
    private static var flagsLoadTask: Task<[String: FeatureBerryHorizon], Error>?
    private static var flagsLoadGeneration = 0
    static var flags: [String: FeatureBerryHorizon] = [:]
    static var isPresentingWhatsNew = false
    static var locallyReachedCodewords: Set<String> = []
    private static var appConfigurationTask: Task<FeatureBerryRemoteAppConfiguration, Error>?
    static var resolvedReleaseCodeword: String?

    static func isLocallyReached(appShortName: String, baseURL: URL, codeword: String) -> Bool {
        let scope = [appShortName, baseURL.absoluteString, codeword]
        let key = (try? JSONEncoder().encode(scope).base64EncodedString()) ?? codeword
        return locallyReachedCodewords.contains(key)
    }

    static func markLocallyReached(appShortName: String, baseURL: URL, codeword: String) {
        let scope = [appShortName, baseURL.absoluteString, codeword]
        let key = (try? JSONEncoder().encode(scope).base64EncodedString()) ?? codeword
        locallyReachedCodewords.insert(key)
    }
    /// Posted on the main actor whenever the cached feature flag map changes.
    public static let flagsDidUpdate = Notification.Name("FeatureBerry.flagsDidUpdate")
    /// The most recent flag-load error, if the last fetch failed.
    public internal(set) static var flagsLoadError: Error?
    /// Posted on the main actor after the user's testing mode changes.
    public static let userIsTestingChangedNotification = Notification.Name("FeatureBerry.userIsTestingChanged")
    /// Called on the main actor when the user's testing mode changes.
    public static var onUserIsTestingChanged: ((Bool) -> Void)?

    /// Whether the user has opted in to testing features, persisted on this device across app launches.
    public static var userIsTesting: Bool {
        get { flagDefaults.bool(forKey: userIsTestingDefaultsKey) }
        set {
            guard newValue != userIsTesting else { return }
            flagDefaults.set(newValue, forKey: userIsTestingDefaultsKey)
            NotificationCenter.default.post(name: userIsTestingChangedNotification, object: nil)
            onUserIsTestingChanged?(newValue)
        }
    }

    /// Same as `userIsTesting`, for callers that prefer the SDK's capitalized API.
    public static var UserIsTesting: Bool { userIsTesting }

    public static var isTestingSessionEnabled: Bool { userIsTesting }

    /// Changes testing mode. The first time the user enables it they are asked to accept a tester name.
    /// Returns the resulting state; enabling is cancelled if the user declines the name.
    @discardableResult
    public static func setUserIsTesting(_ enabled: Bool) async -> Bool {
        if enabled && !userIsTesting {
            do {
                guard try await FeatureBerryIdentity.acceptedIdentity(appShortName: client?.appShortName) != nil else {
                    return userIsTesting
                }
            } catch {
                // Without a device identifier no name can be assigned; testing mode still works.
            }
        }
        userIsTesting = enabled
        return userIsTesting
    }

    /// Configure feature flags with the app's SDK API key and FeatureBerry short name.
    /// The full flag map is prefetched and persisted to the configured app group.
    public static func configure(
        apiKey: String,
        baseURL: URL = FeatureBerryConfiguration.defaultBaseURL,
        appGroupID: String? = nil
    ) {
        configureSDK(apiKey: apiKey, appShortName: nil, baseURL: baseURL, appGroupID: appGroupID)
    }

    @available(*, deprecated, message: "Pass only apiKey; appShortName is resolved by the SDK configuration API.")
    public static func configure(
        apiKey: String,
        appShortName: String,
        baseURL: URL = FeatureBerryConfiguration.defaultBaseURL,
        appGroupID: String? = nil
    ) {
        configureSDK(apiKey: apiKey, appShortName: appShortName, baseURL: baseURL, appGroupID: appGroupID)
    }

    private static func configureSDK(
        apiKey: String,
        appShortName: String?,
        baseURL: URL,
        appGroupID: String?
    ) {
        horizons.removeAll()
        pendingHorizonRequests.removeAll()
        features = nil
        handledReached.removeAll()
        flagsLoadTask?.cancel()
        flagsLoadTask = nil
        appConfigurationTask?.cancel()
        appConfigurationTask = nil
        resolvedReleaseCodeword = nil
        flagsLoadGeneration += 1
        flagsLoadError = nil
        client = FeatureBerryFeatureClient(apiKey: apiKey, appShortName: appShortName, baseURL: baseURL)
        flagClient = FeatureBerryClient(configuration: FeatureBerryConfiguration(
            apiKey: apiKey, baseURL: baseURL, appGroupID: appGroupID, appShortName: appShortName))
        configureFlagStorage(appGroupID: appGroupID)
        NotificationCenter.default.post(name: configurationChangedNotification, object: nil)
        if appShortName == nil {
            let featureClient = client
            appConfigurationTask = Task {
                guard let featureClient else { throw FeatureBerryError.featureFlagsNotConfigured }
                let configuration = try await featureClient.fetchConfiguration()
                let trimmedName = configuration.appShortName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedName.isEmpty else { throw FeatureBerryError.featureFlagsNotConfigured }
                client = FeatureBerryFeatureClient(apiKey: apiKey, appShortName: trimmedName, baseURL: baseURL)
                var flagConfiguration = FeatureBerryConfiguration(
                    apiKey: apiKey, baseURL: baseURL, appGroupID: appGroupID, appShortName: trimmedName)
                flagClient = FeatureBerryClient(configuration: flagConfiguration)
                return configuration
            }
        }
        Task { try? await refreshFeatures() }
        Task { await loadFlags() }
    }

    private static func resolveAppConfigurationIfNeeded() async throws {
        guard let task = appConfigurationTask else { return }
        let configuration = try await task.value
        let releaseCodeword = configuration.releaseCodeword?.trimmingCharacters(in: .whitespacesAndNewlines)
        resolvedReleaseCodeword = releaseCodeword?.isEmpty == false ? releaseCodeword : nil
    }

    /// Returns a synchronous flag handle. Missing statuses evaluate to `false`.
    public static func Feature(_ codeword: String) -> FeatureBerryFeatureFlag {
        FeatureBerryFeatureFlag(codeword: codeword)
    }

    /// Fetches the app's complete flag map. On failure, the cached map remains available and
    /// `flagsLoadError` contains the error.
    public static func loadFlags() async {
        do { try await resolveAppConfigurationIfNeeded() } catch {
            flagsLoadError = error
            return
        }
        guard let flagClient else {
            flagsLoadError = FeatureBerryError.featureFlagsNotConfigured
            return
        }

        let generation = flagsLoadGeneration
        let task: Task<[String: FeatureBerryHorizon], Error>
        if let flagsLoadTask {
            task = flagsLoadTask
        } else {
            let request = Task {
                return try await flagClient.get(
                    "/flags",
                    as: FeatureBerryFlagsResponse.self
                ).flags
            }
            flagsLoadTask = request
            task = request
        }

        do {
            let values = try await task.value
            guard generation == flagsLoadGeneration else { return }
            flagsLoadTask = nil
            flagsLoadError = nil
            setFlags(values)
        } catch {
            guard generation == flagsLoadGeneration else { return }
            flagsLoadTask = nil
            flagsLoadError = error
        }
    }

    static func configureFlagStorage(appGroupID: String?) {
        flagDefaults = appGroupID.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        setFlags(readPersistedFlags())
    }

    private static func loadPersistedFlagsIfNeeded() {
        guard flags.isEmpty else { return }
        setFlags(readPersistedFlags())
    }

    private static func readPersistedFlags() -> [String: FeatureBerryHorizon] {
        guard let stored = flagDefaults.dictionary(forKey: flagsDefaultsKey) as? [String: String] else {
            return [:]
        }
        let restored = stored.reduce(into: [String: FeatureBerryHorizon]()) { result, entry in
            if let horizon = FeatureBerryHorizon(rawValue: entry.value) {
                result[entry.key] = horizon
            }
        }
        return restored
    }

    private static func setFlags(_ values: [String: FeatureBerryHorizon], persist: Bool = true) {
        guard values != flags else { return }
        flags = values
        if persist {
            flagDefaults.set(values.mapValues { $0.rawValue }, forKey: flagsDefaultsKey)
        }
        NotificationCenter.default.post(name: flagsDidUpdate, object: nil)
    }

    static func flagHorizon(for codeword: String) -> FeatureBerryHorizon? {
        if flags.isEmpty { loadPersistedFlagsIfNeeded() }
        return flags[codeword]
    }

    /// Fetches the app's feature list, using its 12-minute cache unless forced.
    @discardableResult
    public static func refreshFeatures(force: Bool = false) async throws -> [FeatureBerryAppFeature] {
        try await resolveAppConfigurationIfNeeded()
        if !force, let features, Date().timeIntervalSince(features.fetchedAt) < featuresCacheDuration {
            return features.value
        }
        guard let client else { throw FeatureBerryError.featureFlagsNotConfigured }
        let values = try await client.fetchFeatures()
        features = CachedFeatures(value: values, fetchedAt: Date())
        return values
    }

    /// Fetches shipped and testing features once for each host-app bundle version.
    /// Returns `nil` when this version has already been checked.
    public static func fetchWhatsNewData() async throws -> FeatureBerryWhatsNew? {
        guard let version = whatsNewVersion(from: Bundle.main.infoDictionary),
              shouldCheckWhatsNew(currentVersion: version, lastVersion: UserDefaults.standard.string(
                forKey: whatsNewDefaultsKey)),
              !isFetchingWhatsNewData
        else { return nil }
        guard let client else { throw FeatureBerryError.featureFlagsNotConfigured }

        isFetchingWhatsNewData = true
        defer { isFetchingWhatsNewData = false }
        let result = try await client.fetchWhatsNew()
        UserDefaults.standard.set(version, forKey: whatsNewDefaultsKey)
        return result
    }

    @available(*, deprecated, message: "Use fetchWhatsNewData() instead.")
    public static func fetchWhatsNewData(releaseCodeword: String) async throws -> FeatureBerryWhatsNew? {
        guard let version = whatsNewVersion(from: Bundle.main.infoDictionary),
              shouldCheckWhatsNew(currentVersion: version, lastVersion: UserDefaults.standard.string(
                forKey: whatsNewDefaultsKey)),
              !isFetchingWhatsNewData
        else { return nil }
        guard let client else { throw FeatureBerryError.featureFlagsNotConfigured }

        isFetchingWhatsNewData = true
        defer { isFetchingWhatsNewData = false }
        let result = try await client.fetchWhatsNew(releaseCodeword: releaseCodeword)
        UserDefaults.standard.set(version, forKey: whatsNewDefaultsKey)
        return result
    }

    public static func fetchWhatsNewData() async throws -> FeatureBerryWhatsNew? {
        try await resolveAppConfigurationIfNeeded()
        if let releaseCodeword = resolvedReleaseCodeword {
            return try await fetchWhatsNewData(releaseCodeword: releaseCodeword)
        }
        guard let version = whatsNewVersion(from: Bundle.main.infoDictionary),
              shouldCheckWhatsNew(currentVersion: version, lastVersion: UserDefaults.standard.string(
                forKey: whatsNewDefaultsKey)),
              !isFetchingWhatsNewData
        else { return nil }
        guard let client else { throw FeatureBerryError.featureFlagsNotConfigured }
        isFetchingWhatsNewData = true
        defer { isFetchingWhatsNewData = false }
        let result = try await client.fetchWhatsNew()
        UserDefaults.standard.set(version, forKey: whatsNewDefaultsKey)
        return result
    }

    static func whatsNewVersion(from infoDictionary: [String: Any]?) -> String? {
        guard let infoDictionary else { return nil }
        let version = (infoDictionary["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let build = (infoDictionary["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let components = [version, build].compactMap { $0 }.filter { !$0.isEmpty }
        return components.isEmpty ? nil : components.joined(separator: "+")
    }

    static func shouldAlwaysShowWhatsNew(from infoDictionary: [String: Any]?) -> Bool {
        (infoDictionary?["ShowWhatsNewAlways"] as? NSNumber)?.intValue == 1
    }

    static func shouldCheckWhatsNew(
        currentVersion: String?, lastVersion: String?, alwaysShow: Bool = false
    ) -> Bool {
        if alwaysShow { return true }
        guard let currentVersion = currentVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
              !currentVersion.isEmpty
        else { return false }
        return currentVersion != lastVersion
    }

    private static var whatsNewDefaultsKey: String {
        "\(whatsNewVersionDefaultsKey).\(Bundle.main.bundleIdentifier ?? "unknown")"
    }

    static var whatsNewPresentationKey: String {
        "\(whatsNewPresentationDefaultsKey).\(Bundle.main.bundleIdentifier ?? "unknown")"
    }

    /// Fetches a feature's current Horizon status, using its seven-minute cache unless forced.
    @discardableResult
    public static func refreshFeature(codeword: String, force: Bool = false) async throws -> FeatureBerryHorizon {
        if !force, let cached = validHorizon(for: codeword) {
            return cached
        }
        guard let client else { throw FeatureBerryError.featureFlagsNotConfigured }
        let value = try await client.fetchHorizon(codeword: codeword)
        horizons[codeword] = CachedHorizon(value: value, fetchedAt: Date())
        if flags.isEmpty { loadPersistedFlagsIfNeeded() }
        var updatedFlags = flags
        updatedFlags[codeword] = value
        setFlags(updatedFlags)
        return value
    }

    static func cachedHorizon(for codeword: String) -> FeatureBerryHorizon? {
        if let horizon = flagHorizon(for: codeword) { return horizon }
        guard let value = validHorizon(for: codeword) else {
            guard client != nil, pendingHorizonRequests.insert(codeword).inserted else { return nil }
            Task {
                defer { pendingHorizonRequests.remove(codeword) }
                _ = try? await refreshFeature(codeword: codeword)
            }
            return nil
        }
        return value
    }

    private static func validHorizon(for codeword: String) -> FeatureBerryHorizon? {
        guard let cached = horizons[codeword],
              Date().timeIntervalSince(cached.fetchedAt) < horizonCacheDuration
        else { return nil }
        return cached.value
    }

    static func cacheHorizon(_ horizon: FeatureBerryHorizon, for codeword: String, fetchedAt: Date = Date()) {
        horizons[codeword] = CachedHorizon(value: horizon, fetchedAt: fetchedAt)
        if flags.isEmpty { loadPersistedFlagsIfNeeded() }
        var updatedFlags = flags
        updatedFlags[codeword] = horizon
        setFlags(updatedFlags, persist: false)
    }

}

@MainActor
public struct FeatureBerryFeatureFlag {
    public let codeword: String

    public var Live: Bool {
        FeatureBerry.cachedHorizon(for: codeword) == .shipped
    }

    /// True while the feature is in Testing and the user is in testing mode.
    /// Evaluating a passing flag marks the feature as reached and reports it to FeatureBerry once.
    public var Testing: Bool {
        let isTesting = FeatureBerry.cachedHorizon(for: codeword) == .testing
        let isEnabled = isTesting && FeatureBerry.userIsTesting
        if isEnabled { FeatureBerry.reportReached(codeword) }
        return isEnabled
    }

    public var LiveOrUserIsTesting: Bool {
        let horizon = FeatureBerry.flagHorizon(for: codeword)
        return horizon == .shipped || (horizon == .testing && FeatureBerry.userIsTesting)
    }
}

#if canImport(SwiftUI)
import SwiftUI

@MainActor
public struct FeatureBerryTestingSettings: View {
    private let title: String
    private let tint: Color
    private let onSelect: () -> Void

    public init(title: String = "Test new features", tint: Color = .accentColor, onSelect: @escaping () -> Void) {
        self.title = title
        self.tint = tint
        self.onSelect = onSelect
    }

    public var body: some View {
        Button(title, action: onSelect)
        .tint(tint)
    }
}
#endif
