import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(UIKit)
import UIKit
#endif

enum FeatureBoardTab: CaseIterable {
    case open, testing, closed
}

/// The list shown by a board opened from the settings rows.
enum FeatureBoardKind {
    case featureRequests, testing, updates

    var title: String {
        switch self {
        case .featureRequests: "Feature requests"
        case .testing: "Experimental features"
        case .updates: "Updates"
        }
    }

    var emptyTitle: String {
        switch self {
        case .featureRequests: "No feature requests yet"
        case .testing: "Nothing to test right now"
        case .updates: "No updates yet"
        }
    }

    /// Non-bug features for this board; Updates (shipped features) is newest first.
    func features(in all: [FeatureBerryRoadmapFeature]) -> [FeatureBerryRoadmapFeature] {
        switch self {
        case .featureRequests: return all.filter { !$0.isBug && $0.boardTab == .open }
        case .testing: return all.filter { !$0.isBug && $0.boardTab == .testing }
        case .updates:
            return all.filter { !$0.isBug && $0.boardTab == .closed }.sorted {
                switch ($0.sortDate, $1.sortDate) {
                case let (a?, b?) where a != b: return a > b
                case (_?, nil): return true
                case (nil, _?): return false
                default: return $0.id > $1.id
                }
            }
        }
    }
}

/// The tab selected when the feature board is first presented.
public enum FeatureBerryFeatureBoardInitialTab: Sendable {
    case open, testing

    var boardTab: FeatureBoardTab {
        switch self {
        case .open: .open
        case .testing: .testing
        }
    }

    var boardKind: FeatureBoardKind {
        switch self {
        case .open: .featureRequests
        case .testing: .testing
        }
    }
}

enum BoardTesterName {
    static let adjectives = [
        "Amber", "Blue", "Bold", "Bright", "Brisk", "Calm", "Clever", "Coral",
        "Cosmic", "Cozy", "Daring", "Dazzling", "Dreamy", "Eager", "Emerald", "Fancy",
        "Fuzzy", "Gentle", "Golden", "Happy", "Jolly", "Kind", "Lucky", "Merry",
        "Mighty", "Moonlit", "Nimble", "Peppy", "Playful", "Quiet", "Rapid", "Sunny",
        "Swift", "Teal", "Velvet", "Vivid", "Witty", "Zealous"
    ]
    static let animals = [
        "Badger", "Bear", "Beaver", "Bunny", "Cat", "Cheetah", "Deer", "Dolphin",
        "Eagle", "Falcon", "Finch", "Fox", "Frog", "Gazelle", "Giraffe", "Hedgehog",
        "Koala", "Leopard", "Lion", "Lynx", "Otter", "Owl", "Panda", "Penguin",
        "Puma", "Rabbit", "Raven", "Robin", "Seal", "Sparrow", "Squirrel", "Tiger",
        "Turtle", "Whale", "Wolf", "Wombat", "Yak", "Zebra"
    ]

    static func generate(excluding current: String = "", vendorIdentifier: String?) -> String {
        let suffix = vendorSuffix(from: vendorIdentifier)
        let adjective = adjectives.randomElement()!
        let choices = animals.filter { adjective + $0 + suffix != current }
        return adjective + choices.randomElement()! + suffix
    }

    static func addingVendorSuffix(to name: String, vendorIdentifier: String?) -> String {
        let suffix = vendorSuffix(from: vendorIdentifier)
        guard !suffix.isEmpty else { return name }
        let baseName = name.count >= 4 && name.suffix(4).allSatisfy { $0 >= "0" && $0 <= "9" }
            ? String(name.dropLast(4))
            : name
        return baseName + suffix
    }

    private static func vendorSuffix(from vendorIdentifier: String?) -> String {
        let digits = vendorIdentifier?.filter { $0 >= "0" && $0 <= "9" } ?? ""
        return digits.count >= 4 ? String(digits.suffix(4)) : ""
    }
}

struct BoardRecordingContext: Codable, Sendable {
    let appShortName: String
    let baseURL: URL
    let codeword: String
    let email: String
    var feedback: String
    var testRecordId: Int? = nil
    var featureId: Int? = nil
    var featureTitle: String? = nil
    var testerName: String? = nil
    var vendorId: String? = nil
    var bugTitle: String? = nil
    var bugDescription: String? = nil
    var bugRecordId: Int? = nil

    var isBugReport: Bool { bugTitle != nil }

    func result(identity: FeatureBerryUserIdentity) -> FeatureBerryTestResult {
        let id = vendorId ?? identity.vendorId
        let name = BoardTesterName.addingVendorSuffix(to: testerName ?? identity.testerName, vendorIdentifier: id)
        let submittedFeedback = "Testing as \(name)\n\n\(feedback)"
        return FeatureBerryTestResult(
            testType: .feature, codeword: codeword, vendorId: id, testerName: name,
            outcome: nil, feedback: submittedFeedback, checkedItems: [],
            appShortName: appShortName)
    }
}

struct TestedFeatures {
    let appShortName: String
    let baseURL: URL
    let vendorId: String
    var defaults: UserDefaults = .standard

    private var key: String {
        let scope = [appShortName, baseURL.absoluteString, vendorId]
        let encoded = (try? JSONEncoder().encode(scope).base64EncodedString()) ?? ""
        return "featureberry.testedFeatures.\(encoded)"
    }

    var codewords: Set<String> { Set(defaults.stringArray(forKey: key) ?? []) }

    func markTested(_ codeword: String) {
        var values = codewords
        values.insert(codeword)
        defaults.set(Array(values), forKey: key)
    }
}

struct SubmittedFeatureFeedback {
    let appShortName: String
    let baseURL: URL
    let vendorId: String
    var defaults: UserDefaults = .standard

    private var key: String {
        let scope = [appShortName, baseURL.absoluteString, vendorId]
        let encoded = (try? JSONEncoder().encode(scope).base64EncodedString()) ?? ""
        return "featureberry.submittedFeatureFeedback.\(encoded)"
    }

    func feedback(for codeword: String) -> String? {
        guard !codeword.isEmpty else { return nil }
        return defaults.dictionary(forKey: key)?[codeword] as? String
    }

    func setFeedback(_ feedback: String, for codeword: String) {
        guard !codeword.isEmpty else { return }
        var values = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        values[codeword] = feedback
        defaults.set(values, forKey: key)
    }
}

struct ReachedFeatures {
    let appShortName: String
    let baseURL: URL
    let vendorId: String
    var defaults: UserDefaults = .standard
    /// `featureberry.reachedFeatures` tracks reached features; `featureberry.reachedSynced` tracks those the server acknowledged.
    var namespace = "featureberry.reachedFeatures"

    private var key: String {
        let scope = [appShortName, baseURL.absoluteString, vendorId]
        let encoded = (try? JSONEncoder().encode(scope).base64EncodedString()) ?? ""
        return "\(namespace).\(encoded)"
    }

    var codewords: Set<String> { Set(defaults.stringArray(forKey: key) ?? []) }

    func setReached(_ reached: Bool, for codeword: String) {
        var values = codewords
        if reached { values.insert(codeword) } else { values.remove(codeword) }
        defaults.set(Array(values), forKey: key)
    }
}

enum FeatureBoardProgressMigration {
    static func migrate(
        appShortName: String, baseURL: URL, identity: FeatureBerryUserIdentity, defaults: UserDefaults = .standard
    ) throws {
        let scope = [appShortName, baseURL.absoluteString, identity.vendorId]
        let key = "featureberry.identityMigration." + (try JSONEncoder().encode(scope)).base64EncodedString()
        guard !defaults.bool(forKey: key) else { return }
        let reached = ReachedFeatures(
            appShortName: appShortName, baseURL: baseURL, vendorId: identity.vendorId, defaults: defaults)
        let legacyReached = ReachedFeatures(
            appShortName: appShortName, baseURL: baseURL, vendorId: identity.vendorId, defaults: .standard)
        for codeword in legacyReached.codewords { reached.setReached(true, for: codeword) }
        if let oldName = defaults.string(forKey: "featureberry.testerName.\(appShortName)") {
            let oldReached = ReachedFeatures(
                appShortName: appShortName, baseURL: baseURL, vendorId: oldName, defaults: defaults)
            for codeword in oldReached.codewords { reached.setReached(true, for: codeword) }
        }
        let tested = TestedFeatures(
            appShortName: appShortName, baseURL: baseURL, vendorId: identity.vendorId, defaults: defaults)
        let oldEmail = defaults.string(forKey: "featureberry.email.\(appShortName)") ?? ""
        let oldTested = TestedFeatures(
            appShortName: appShortName, baseURL: baseURL, vendorId: oldEmail, defaults: defaults)
        for codeword in oldTested.codewords { tested.markTested(codeword) }
        defaults.set(true, forKey: key)
    }
}

enum BoardFeedbackAccess {
    static func canSubmit(hasReached: Bool, recoveringRecording: Bool) -> Bool {
        hasReached || recoveringRecording
    }
}

public struct FeatureBerryMedia: Decodable, Sendable, Equatable {
    public let url: String
    public let mimeType: String?
    public let thumbnailURL: String?

    public var isVideo: Bool {
        if let mimeType, mimeType.lowercased().hasPrefix("video/") { return true }
        return ["mp4", "mov", "m4v"].contains(URL(string: url)?.pathExtension.lowercased() ?? "")
    }

    private enum CodingKeys: String, CodingKey {
        case url
        case src
        case fileURL
        case fileUrl
        case mimeType
        case type
        case kind
        case thumbnailURL
        case thumbnailUrl
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = try container.decodeIfPresent(String.self, forKey: .url)
            ?? container.decodeIfPresent(String.self, forKey: .src)
            ?? container.decodeIfPresent(String.self, forKey: .fileURL)
            ?? container.decode(String.self, forKey: .fileUrl)
        mimeType = try container.decodeIfPresent(String.self, forKey: .mimeType)
            ?? container.decodeIfPresent(String.self, forKey: .type)
            ?? container.decodeIfPresent(String.self, forKey: .kind)
        thumbnailURL = try container.decodeIfPresent(String.self, forKey: .thumbnailURL)
            ?? container.decodeIfPresent(String.self, forKey: .thumbnailUrl)
    }
}

public struct FeatureBerryRoadmapFeature: Decodable, Identifiable, Sendable {
    public let id: Int
    public let title: String
    public let description: String?
    public let status: String?
    public let horizon: String?
    public let priority: Int?
    public let voteCount: Int
    public let links: [String: String]
    public let codeword: String?
    public let hasVoted: Bool
    public let isBug: Bool
    public let unreadAdminCommentCount: Int
    public let attachments: [FeatureBerryMedia]
    /// When the feature shipped, falling back to its update or creation time. Used to order Shipped newest first.
    let sortDate: Date?
    private let featureDetailURL: String?

    init(pendingRecording context: BoardRecordingContext) {
        id = context.featureId ?? -1
        title = context.featureTitle ?? context.codeword
        description = nil
        status = nil
        horizon = "Testing"
        priority = nil
        voteCount = 0
        links = [:]
        codeword = context.codeword
        hasVoted = false
        isBug = false
        unreadAdminCommentCount = 0
        attachments = []
        sortDate = nil
        featureDetailURL = nil
    }

    init(submittedBugID: Int, title: String, description: String?) {
        id = submittedBugID
        self.title = title
        self.description = description
        status = "Open"
        horizon = nil
        priority = nil
        voteCount = 0
        links = [:]
        codeword = nil
        hasVoted = false
        isBug = true
        unreadAdminCommentCount = 0
        attachments = []
        sortDate = nil
        featureDetailURL = nil
    }

    /// A copy flagged as a bug, for entries from the bugs endpoint that omit `isBug`.
    func markedAsBug() -> FeatureBerryRoadmapFeature {
        FeatureBerryRoadmapFeature(copying: self, isBug: true)
    }

    private init(copying other: FeatureBerryRoadmapFeature, isBug: Bool) {
        id = other.id
        title = other.title
        description = other.description
        status = other.status
        horizon = other.horizon
        priority = other.priority
        voteCount = other.voteCount
        links = other.links
        codeword = other.codeword
        hasVoted = other.hasVoted
        self.isBug = isBug
        unreadAdminCommentCount = other.unreadAdminCommentCount
        attachments = other.attachments
        sortDate = other.sortDate
        featureDetailURL = other.featureDetailURL
    }

    public var detailURL: String? {
        Self.link(in: links, matching: ["FeatureDetail", "featureDetail", "detail", "details"])
            ?? featureDetailURL
    }

    public var voteURL: String? {
        Self.link(in: links, matching: ["Vote", "vote", "VoteURL", "voteURL"])
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case description
        case status
        case horizon
        case priority
        case voteCount
        case links
        case codeword
        case Codeword
        case hasVoted
        case isBug
        case unreadAdminCommentCount
        case attachments
        case media
        case shippedAt
        case updatedAt
        case createdAt
        case statusLabel
        case featureDetailURL
        case featureDetailUrl
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        status = try Self.decodeStatus(container, key: .status, names: ["Backlog", "InProgress", "Done"])
            ?? container.decodeIfPresent(String.self, forKey: .statusLabel)
        horizon = try Self.decodeStatus(
            container, key: .horizon, names: ["Future", "UpNext", "InProgress", "Shipped", "Testing"])
        priority = try container.decodeIfPresent(Int.self, forKey: .priority)
        voteCount = try container.decodeIfPresent(Int.self, forKey: .voteCount) ?? 0
        links = try container.decodeIfPresent([String: String].self, forKey: .links) ?? [:]
        codeword = try container.decodeIfPresent(String.self, forKey: .codeword)
            ?? container.decodeIfPresent(String.self, forKey: .Codeword)
        hasVoted = try container.decodeIfPresent(Bool.self, forKey: .hasVoted)
            ?? false
        isBug = try container.decodeIfPresent(Bool.self, forKey: .isBug) ?? false
        unreadAdminCommentCount = try container.decodeIfPresent(Int.self, forKey: .unreadAdminCommentCount) ?? 0
        guard unreadAdminCommentCount >= 0 else {
            throw DecodingError.dataCorruptedError(
                forKey: .unreadAdminCommentCount, in: container, debugDescription: "Unread count cannot be negative")
        }
        attachments = try container.decodeIfPresent([FeatureBerryMedia].self, forKey: .attachments)
            ?? container.decodeIfPresent([FeatureBerryMedia].self, forKey: .media)
            ?? []
        sortDate = [CodingKeys.shippedAt, .updatedAt, .createdAt].lazy
            .compactMap { (try? container.decodeIfPresent(String.self, forKey: $0)).flatMap(Self.parseDate) }
            .first
        featureDetailURL = try container.decodeIfPresent(String.self, forKey: .featureDetailURL)
            ?? container.decodeIfPresent(String.self, forKey: .featureDetailUrl)
    }

    private static func parseDate(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    private static func decodeStatus(
        _ container: KeyedDecodingContainer<CodingKeys>, key: CodingKeys, names: [String]
    ) throws -> String? {
        guard container.contains(key), try !container.decodeNil(forKey: key) else { return nil }
        if let value = try? container.decode(String.self, forKey: key) { return value }
        let value = try container.decode(Int.self, forKey: key)
        guard names.indices.contains(value) else {
            throw DecodingError.dataCorruptedError(
                forKey: key, in: container, debugDescription: "Unknown \(key.stringValue) value: \(value)")
        }
        return names[value]
    }

    var isClosed: Bool {
        [status, horizon].compactMap { $0 }.contains {
            let value = $0.lowercased()
            return value == "done" || value.contains("closed") || value.contains("shipped")
        }
    }

    var boardTab: FeatureBoardTab {
        if horizon?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "testing" {
            return .testing
        }
        return isClosed ? .closed : .open
    }

    fileprivate static func link(in links: [String: String], matching names: [String]) -> String? {
        for name in names {
            if let value = links[name], !value.isEmpty { return value }
        }
        return nil
    }
}

public struct FeatureBerryRoadmapResponse: Decodable, Sendable {
    public let features: [FeatureBerryRoadmapFeature]
    public let profileURL: String?

    private enum CodingKeys: String, CodingKey {
        case features
        case links
        case profileURL
        case ProfileURL
        case profileUrl
    }

    private struct Links: Decodable {
        let values: [String: String]

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            values = try container.decode([String: String].self)
        }
    }

    public init(from decoder: Decoder) throws {
        if var unkeyed = try? decoder.unkeyedContainer() {
            var decoded: [FeatureBerryRoadmapFeature] = []
            while !unkeyed.isAtEnd {
                decoded.append(try unkeyed.decode(FeatureBerryRoadmapFeature.self))
            }
            features = decoded
            profileURL = nil
            return
        }

        let container = try decoder.container(keyedBy: CodingKeys.self)
        features = try container.decodeIfPresent([FeatureBerryRoadmapFeature].self, forKey: .features) ?? []
        let links = try container.decodeIfPresent(Links.self, forKey: .links)?.values ?? [:]
        profileURL = try container.decodeIfPresent(String.self, forKey: .profileURL)
            ?? container.decodeIfPresent(String.self, forKey: .ProfileURL)
            ?? container.decodeIfPresent(String.self, forKey: .profileUrl)
            ?? FeatureBerryRoadmapFeature.link(in: links, matching: ["ProfileURL", "profileURL", "profile"])
            ?? features.first.flatMap {
                FeatureBerryRoadmapFeature.link(in: $0.links, matching: ["ProfileURL", "profileURL", "profile"])
            }
    }
}

public struct FeatureBerryFeatureSuggestion: Encodable, Sendable {
    public let appShortName: String
    public let title: String
    public let description: String?

    public init(
        appShortName: String, title: String, description: String? = nil
    ) {
        self.appShortName = appShortName
        self.title = title
        self.description = description
    }

    private enum CodingKeys: String, CodingKey {
        case appShortName
        case title
        case description
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(appShortName, forKey: .appShortName)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(description, forKey: .description)
    }
}

struct FeatureBoardConfiguration: Sendable, Equatable {
    let appShortName: String
    let apiKey: String
    let baseURL: URL

    init(appShortName: String, apiKey: String, baseURL: URL) {
        self.appShortName = appShortName
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.baseURL = baseURL
    }
}

struct FeatureBoardClient: Sendable {
    static let featuresPath = "/api/sdk/roadmap/features"
    static let suggestionPath = "/api/sdk/v1/submissions/features"
    static let votesPath = "/api/sdk/v1/feature-votes"
    private let configuration: FeatureBoardConfiguration
    private let session: URLSession

    init(configuration: FeatureBoardConfiguration, session: URLSession = .shared) {
        self.configuration = configuration
        self.session = session
    }

    func makeFeaturesRequest(identity: FeatureBerryUserIdentity? = nil) throws -> URLRequest {
        guard !configuration.apiKey.isEmpty,
              !configuration.apiKey.hasPrefix("$(") else {
            throw FeatureBerryError.invalidSDKKey
        }
        if identity != nil, (configuration.baseURL.scheme?.lowercased() != "https"
            || configuration.baseURL.host?.isEmpty != false
            || configuration.baseURL.user != nil || configuration.baseURL.password != nil) {
            throw FeatureBerryError.invalidURL
        }
        guard var components = URLComponents(url: configuration.baseURL, resolvingAgainstBaseURL: false) else {
            throw FeatureBerryError.invalidURL
        }
        components.path = Self.featuresPath
        components.queryItems = [
            URLQueryItem(name: "appShortName", value: configuration.appShortName),
            URLQueryItem(name: "apiKey", value: configuration.apiKey)
        ]
        guard let url = components.url else { throw FeatureBerryError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let identity {
            request.setValue(identity.vendorId, forHTTPHeaderField: "X-FeatureBerry-Vendor-Id")
            if !identity.testerName.isEmpty {
                request.setValue(identity.testerName, forHTTPHeaderField: "X-FeatureBerry-Tester-Name")
            }
        }
        return request
    }

    func makeSuggestionRequest(_ suggestion: FeatureBerryFeatureSuggestion, identity: FeatureBerryUserIdentity? = nil) throws -> URLRequest {
        try makeV1PostRequest(
            path: Self.suggestionPath,
            body: JSONEncoder().encode(suggestion),
            identity: identity)
    }

    func makeVoteRequest(identity: FeatureBerryUserIdentity, codeword: String) throws -> URLRequest {
        guard !codeword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw FeatureBerryError.invalidURL
        }
        return try makeV1PostRequest(
            path: Self.votesPath,
            body: JSONEncoder().encode(Vote(
                appShortName: configuration.appShortName, codeword: codeword)),
            identity: identity)
    }

    private func makeV1PostRequest(
        path: String,
        body: Data,
        identity: FeatureBerryUserIdentity? = nil
    ) throws -> URLRequest {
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
        components.query = nil
        guard let url = components.url else { throw FeatureBerryError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(configuration.apiKey, forHTTPHeaderField: "X-Api-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let identity {
            request.setValue(identity.vendorId, forHTTPHeaderField: "X-FeatureBerry-Vendor-Id")
            if !identity.testerName.isEmpty {
                request.setValue(identity.testerName, forHTTPHeaderField: "X-FeatureBerry-Tester-Name")
            }
        }
        request.httpBody = body
        return request
    }

    func fetchFeatures(identity: FeatureBerryUserIdentity? = nil) async throws -> FeatureBerryRoadmapResponse {
        do {
            return try await fetchFeaturesResponse(identity: identity)
        } catch let FeatureBerryError.api(status, _) where identity != nil && (500..<600).contains(status) {
            return try await fetchFeaturesResponse(identity: nil)
        } catch let FeatureBerryError.badStatus(status) where identity != nil && (500..<600).contains(status) {
            return try await fetchFeaturesResponse(identity: nil)
        } catch let FeatureBerryError.http(status, _) where identity != nil && (500..<600).contains(status) {
            return try await fetchFeaturesResponse(identity: nil)
        }
    }

    private func fetchFeaturesResponse(
        identity: FeatureBerryUserIdentity?
    ) async throws -> FeatureBerryRoadmapResponse {
        let request = try makeFeaturesRequest(identity: identity)
        let (data, response) = try await session.data(
            for: request, delegate: identity == nil ? nil : FeatureBoardNoRedirectDelegate.shared)
        try Self.validate(response: response, data: data)
        return try JSONDecoder().decode(FeatureBerryRoadmapResponse.self, from: data)
    }

    func suggest(_ suggestion: FeatureBerryFeatureSuggestion, identity: FeatureBerryUserIdentity? = nil) async throws {
        let (data, response) = try await session.data(
            for: makeSuggestionRequest(suggestion, identity: identity), delegate: FeatureBoardNoRedirectDelegate.shared)
        try Self.validate(response: response, data: data)
    }

    func vote(identity: FeatureBerryUserIdentity, codeword: String) async throws {
        let (data, response) = try await session.data(
            for: makeVoteRequest(identity: identity, codeword: codeword), delegate: FeatureBoardNoRedirectDelegate.shared)
        try Self.validate(response: response, data: data)
    }

    private struct Vote: Encodable {
        let appShortName: String
        let codeword: String
    }

    private static func validate(response: URLResponse, data: Data) throws {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw FeatureBerryError.make(statusCode: http.statusCode, responseBody: data)
        }
    }
}
