#if canImport(SwiftUI) && canImport(UIKit) && canImport(ReplayKit)
import Combine
import AVKit
import Observation
import SwiftUI
import UIKit

/// Shared state and actions for the drop-in Feature Board settings section.
@MainActor
@Observable
public final class FeatureBoardSDK {
    public static let shared = FeatureBoardSDK()

    private var testingMode = FeatureBerry.userIsTesting
    public var isTestMode: Bool {
        get { testingMode }
        set { FeatureBerry.userIsTesting = newValue }
    }
    public private(set) var featureRequestCount = 0
    public private(set) var testFeatureCount = 0
    public private(set) var updatesCount = 0
    public private(set) var bugUnreadCount = 0
    public private(set) var featureRequestUnreadCount = 0
    public private(set) var testFeatureUnreadCount = 0
    public private(set) var errorMessage: String?

    enum Destination: String, Identifiable {
        case reportBug, featureRequests, testFeatures, updates
        var id: String { rawValue }

        var kind: FeatureBoardKind {
            switch self {
            case .testFeatures: .testing
            case .updates: .updates
            case .reportBug, .featureRequests: .featureRequests
            }
        }
    }
    var destination: Destination?
    @ObservationIgnored private var testingObserver: AnyCancellable?
    @ObservationIgnored private var requestGeneration = 0
    @ObservationIgnored private var countsConfiguration: FeatureBoardConfiguration?
    @ObservationIgnored private var releaseConfiguration: FeatureBoardConfiguration?
    @ObservationIgnored private var releaseCodeword: String?

    private init() {
        testingObserver = NotificationCenter.default.publisher(for: FeatureBerry.userIsTestingChangedNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.testingMode = FeatureBerry.userIsTesting
                }
            }
    }

    public func openReportBug() { open(.reportBug) }
    public func openFeatureRequests() { open(.featureRequests) }
    public func openTestFeatures() { open(.testFeatures) }
    public func openUpdates() { open(.updates) }
    func registerReleaseCodeword(_ codeword: String, configuration: FeatureBoardConfiguration) {
        releaseCodeword = codeword
        releaseConfiguration = configuration
    }

    func registeredReleaseCodeword(for configuration: FeatureBoardConfiguration) -> String? {
        releaseConfiguration == configuration ? releaseCodeword : nil
    }

    func dismissDestination() {
        destination = nil
    }

    private func open(_ destination: Destination) {
        guard Self.configuration != nil else {
            errorMessage = FeatureBerryError.featureFlagsNotConfigured.localizedDescription
            return
        }
        self.destination = destination
    }

    fileprivate static var configuration: FeatureBoardConfiguration? {
        guard let client = FeatureBerry.client else { return nil }
        return FeatureBoardConfiguration(
            appShortName: client.appShortName, apiKey: client.apiKey, baseURL: client.baseURL)
    }

    /// Refreshes the counts from the roadmap. Errors are exposed in `errorMessage`.
    public func refreshCounts() async {
        requestGeneration += 1
        let generation = requestGeneration
        guard let configuration = Self.configuration else {
            featureRequestCount = 0
            testFeatureCount = 0
            updatesCount = 0
            bugUnreadCount = 0
            featureRequestUnreadCount = 0
            testFeatureUnreadCount = 0
            countsConfiguration = nil
            errorMessage = FeatureBerryError.featureFlagsNotConfigured.localizedDescription
            return
        }
        if countsConfiguration != configuration {
            featureRequestCount = 0
            testFeatureCount = 0
            updatesCount = 0
            bugUnreadCount = 0
            featureRequestUnreadCount = 0
            testFeatureUnreadCount = 0
            countsConfiguration = configuration
        }
        do {
            let identity = try? FeatureBerryIdentity.current(appShortName: configuration.appShortName)
            async let featureResponse = FeatureBoardClient(configuration: configuration)
                .fetchFeatures(identity: identity)
            async let bugResponse = identity == nil ? nil
                : try? FeatureBoardDiscussionClient(configuration: configuration).fetchBugs(identity: identity!)
            let response = try await featureResponse
            let bugs = await bugResponse
            guard !Task.isCancelled, generation == requestGeneration, Self.configuration == configuration else { return }
            updateCounts(response, configuration: configuration)
            if let bugs {
                var unreadByID: [Int: Int] = [:]
                for feature in response.features where feature.isBug {
                    unreadByID[feature.id] = max(
                        unreadByID[feature.id] ?? 0, feature.unreadAdminCommentCount)
                }
                for bug in bugs {
                    unreadByID[bug.id] = max(unreadByID[bug.id] ?? 0, bug.unreadAdminCommentCount)
                }
                bugUnreadCount = unreadByID.values.reduce(0, +)
            }
            errorMessage = nil
        } catch {
            guard !Task.isCancelled, generation == requestGeneration, Self.configuration == configuration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func updateCounts(_ response: FeatureBerryRoadmapResponse, configuration: FeatureBoardConfiguration) {
        guard Self.configuration == configuration else { return }
        requestGeneration += 1
        countsConfiguration = configuration
        featureRequestCount = FeatureBoardKind.featureRequests.features(in: response.features).count
        testFeatureCount = FeatureBoardKind.testing.features(in: response.features).count
        updatesCount = FeatureBoardKind.updates.features(in: response.features).count
        featureRequestUnreadCount = FeatureBoardKind.featureRequests.features(in: response.features)
            .reduce(0) { $0 + $1.unreadAdminCommentCount }
        testFeatureUnreadCount = FeatureBoardKind.testing.features(in: response.features)
            .reduce(0) { $0 + $1.unreadAdminCommentCount }
        bugUnreadCount = response.features.filter(\.isBug)
            .reduce(0) { $0 + $1.unreadAdminCommentCount }
    }

    fileprivate func clearError() { errorMessage = nil }
}

/// Icon and text colors for the Feature Board settings rows. A `nil` color uses the system default.
public struct FeatureBoardSettingsColors: Sendable, Equatable {
    public var iconLight: Color?
    public var iconDark: Color?
    public var textLight: Color?
    public var textDark: Color?
    public var countLight: Color?
    public var countDark: Color?
    public var chevronLight: Color?
    public var chevronDark: Color?

    public init(
        iconLight: Color? = nil, iconDark: Color? = nil, textLight: Color? = nil, textDark: Color? = nil,
        countLight: Color? = nil, countDark: Color? = nil,
        chevronLight: Color? = nil, chevronDark: Color? = nil
    ) {
        self.iconLight = iconLight
        self.iconDark = iconDark
        self.textLight = textLight
        self.textDark = textDark
        self.countLight = countLight
        self.countDark = countDark
        self.chevronLight = chevronLight
        self.chevronDark = chevronDark
    }

    func icon(for scheme: ColorScheme) -> Color? { scheme == .dark ? iconDark : iconLight }
    func text(for scheme: ColorScheme) -> Color? { scheme == .dark ? textDark : textLight }
    func count(for scheme: ColorScheme) -> Color? { scheme == .dark ? countDark : countLight }
    func chevron(for scheme: ColorScheme) -> Color {
        (scheme == .dark ? chevronDark : chevronLight) ?? Color(uiColor: .tertiaryLabel)
    }
}

private struct FeatureBoardSettingsColorsKey: EnvironmentKey {
    static let defaultValue = FeatureBoardSettingsColors()
}

private struct FeatureBoardPushedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True when a board page is pushed on the host's navigation stack instead of shown in a sheet.
    var featureBoardPushed: Bool {
        get { self[FeatureBoardPushedKey.self] }
        set { self[FeatureBoardPushedKey.self] = newValue }
    }

    var featureBoardSettingsColors: FeatureBoardSettingsColors {
        get { self[FeatureBoardSettingsColorsKey.self] }
        set { self[FeatureBoardSettingsColorsKey.self] = newValue }
    }
}

extension View {
    /// Sets the icon, text, count-number and chevron colors for light and dark mode.
    public func featureBoardSettingsColors(_ colors: FeatureBoardSettingsColors) -> some View {
        environment(\.featureBoardSettingsColors, colors)
    }

    public func featureBoardSettingsColors(
        iconLight: Color? = nil, iconDark: Color? = nil, textLight: Color? = nil, textDark: Color? = nil,
        countLight: Color? = nil, countDark: Color? = nil,
        chevronLight: Color? = nil, chevronDark: Color? = nil
    ) -> some View {
        featureBoardSettingsColors(FeatureBoardSettingsColors(
            iconLight: iconLight, iconDark: iconDark, textLight: textLight, textDark: textDark,
            countLight: countLight, countDark: countDark,
            chevronLight: chevronLight, chevronDark: chevronDark))
    }
}

/// How the settings rows show their pages.
public enum FeatureBoardPresentation: Sendable {
    /// Pages open in a sheet. Works anywhere.
    case sheet
    /// Pages slide in from the right on the host's navigation stack. The settings screen must be inside a `NavigationStack`.
    case push
}

/// A native settings section for reporting bugs and opening the Feature Board.
@MainActor
public struct FeatureBoardSettingsSection: View {
    private let title: String
    private let releaseCodeword: String?
    private let presentation: FeatureBoardPresentation
    @State private var sdk = FeatureBoardSDK.shared

    public init(title: String = "XXX", presentation: FeatureBoardPresentation = .sheet) {
        self.title = title
        self.releaseCodeword = nil
        self.presentation = presentation
    }

    public init(
        title: String = "XXX", releaseCodeword: String,
        presentation: FeatureBoardPresentation = .sheet
    ) {
        self.title = title
        self.releaseCodeword = releaseCodeword
        self.presentation = presentation
    }

    public var body: some View {
        @Bindable var sdk = sdk
        Section {
            FeatureBoardSettingsRow(
                presentation: presentation,
                title: "Report a bug", systemImage: "ladybug", count: nil,
                unreadCount: sdk.bugUnreadCount
            ) {
                open(.reportBug)
            } pushed: { pushedPage(.reportBug) }
            FeatureBoardSettingsRow(
                presentation: presentation,
                title: "Feature requests", systemImage: "lightbulb", count: sdk.featureRequestCount,
                unreadCount: sdk.featureRequestUnreadCount
            ) {
                open(.featureRequests)
            } pushed: { pushedPage(.featureRequests) }
            FeatureBoardSettingsRow(
                presentation: presentation,
                title: sdk.isTestMode ? "Experimental features on" : "Try experimental features",
                systemImage: sdk.isTestMode ? "flask.fill" : "flask",
                count: sdk.testFeatureCount,
                unreadCount: sdk.testFeatureUnreadCount
            ) {
                open(.testFeatures)
            } pushed: { pushedPage(.testFeatures) }
            FeatureBoardSettingsRow(
                presentation: presentation,
                title: Self.updatesTitle, systemImage: "sparkles", count: nil, unreadCount: 0
            ) {
                open(.updates)
            } pushed: { pushedPage(.updates) }
        } header: {
            Text(title)
        } footer: {
            PoweredByFeatureBerryView()
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
                .padding(.bottom, 8)
        }
        .task { await sdk.refreshCounts() }
        .onReceive(NotificationCenter.default.publisher(for: FeatureBerry.configurationChangedNotification)) { _ in
            Task { await sdk.refreshCounts() }
        }
        .sheet(item: $sdk.destination, onDismiss: {
            Task { await sdk.refreshCounts() }
        }) { _ in
            settingsSheet
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .alert("Feature Board", isPresented: Binding(
            get: { sdk.errorMessage != nil && sdk.destination == nil },
            set: { if !$0 { sdk.clearError() } }
        )) {
            Button("OK") { sdk.clearError() }
        } message: {
            Text(sdk.errorMessage ?? "")
        }
    }

    private var settingsSheet: some View {
        settingsPage(for: sdk.destination)
    }

    private func pushedPage(_ destination: FeatureBoardSDK.Destination) -> some View {
        settingsPage(for: destination)
            .environment(\.featureBoardPushed, true)
            .onDisappear { Task { await sdk.refreshCounts() } }
    }

    @ViewBuilder
    private func settingsPage(for destination: FeatureBoardSDK.Destination?) -> some View {
        if let destination, let configuration = FeatureBoardSDK.configuration {
            switch destination {
            case .reportBug:
                FeatureBoardBugReportsView(configuration: configuration)
            case .updates:
                WhatsNewSettingsView(
                    configuration: configuration,
                    releaseCodeword: releaseCodeword ?? sdk.registeredReleaseCodeword(for: configuration))
            case .featureRequests, .testFeatures:
                FeatureBoardView(
                    appShortName: configuration.appShortName,
                    apiKey: configuration.apiKey,
                    baseURL: configuration.baseURL,
                    kind: destination.kind)
            }
        } else {
            Text(FeatureBerryError.featureFlagsNotConfigured.localizedDescription)
        }
    }

    private static var updatesTitle: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        guard let version, !version.isEmpty else { return "Updates" }
        return "Version \(version) updates"
    }

    private func open(_ destination: FeatureBoardSDK.Destination) {
        guard sdk.destination == nil else { return }
        guard presentation == .sheet else { return }
        switch destination {
        case .reportBug: sdk.openReportBug()
        case .featureRequests: sdk.openFeatureRequests()
        case .testFeatures: sdk.openTestFeatures()
        case .updates: sdk.openUpdates()
        }
    }
}

@MainActor
private struct FeatureBoardSettingsRow<Page: View>: View {
    let presentation: FeatureBoardPresentation
    let title: String
    let systemImage: String
    let count: Int?
    let unreadCount: Int
    let action: () -> Void
    @ViewBuilder let pushed: () -> Page
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.featureBoardSettingsColors) private var colors

    var body: some View {
        switch presentation {
        case .sheet:
            Button(action: action) { content(showsChevron: true) }
        case .push:
            NavigationLink { pushed() } label: { content(showsChevron: false) }
        }
    }

    private func content(showsChevron: Bool) -> some View {
        HStack {
            Label {
                Text(title).foregroundStyle(colors.text(for: colorScheme) ?? .primary)
            } icon: {
                Image(systemName: systemImage).foregroundStyle(colors.icon(for: colorScheme) ?? .accentColor)
            }
            Spacer()
            if unreadCount > 0 {
                UnreadBadge(count: unreadCount)
            }
            if let count, count > 0 {
                Text("\(count)")
                    .font(.subheadline)
                    .foregroundStyle(colors.count(for: colorScheme) ?? .secondary)
            }
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(colors.chevron(for: colorScheme))
            }
        }
    }
}

@MainActor
private struct UnreadBadge: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.caption.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.red, in: Capsule())
            .accessibilityLabel("\(count) unread admin comments")
    }
}

@MainActor
private struct FeatureBoardMediaSection: View {
    let attachments: [FeatureBerryMedia]
    let baseURL: URL

    var body: some View {
        if !attachments.isEmpty {
            Section("Media") {
                ForEach(Array(attachments.enumerated()), id: \.offset) { _, attachment in
                    if let url = resolvedURL(for: attachment.url) {
                        if attachment.isVideo {
                            FeatureBoardVideoPlayer(url: url)
                        } else {
                            AsyncImage(url: url) { phase in
                                switch phase {
                                case let .success(image):
                                    image.resizable().scaledToFit()
                                case .failure:
                                    Label("Unable to load image", systemImage: "photo")
                                        .foregroundStyle(.secondary)
                                case .empty:
                                    ProgressView()
                                @unknown default:
                                    EmptyView()
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 100)
                            .listRowInsets(EdgeInsets())
                        }
                    }
                }
            }
        }
    }

    private func resolvedURL(for value: String) -> URL? {
        guard let url = URL(string: value, relativeTo: baseURL)?.absoluteURL,
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return nil }
        return url
    }
}

@MainActor
private struct FeatureBoardVideoPlayer: View {
    let url: URL
    @State private var player: AVPlayer

    init(url: URL) {
        self.url = url
        _player = State(initialValue: AVPlayer(url: url))
    }

    var body: some View {
        VideoPlayer(player: player)
            .frame(height: 220)
            .onDisappear { player.pause() }
    }
}

/// A button that presents the FeatureBerry roadmap as a native sheet.
@MainActor
public struct FeatureBerryFeatureBoardButton: View {
    private let appShortName: String
    private let apiKey: String
    private let baseURL: URL
    private let title: String
    private let initialTab: FeatureBerryFeatureBoardInitialTab
    @State private var isPresented = false

    public init(
        appShortName: String,
        apiKey: String,
        baseURL: URL = FeatureBerryConfiguration.defaultBaseURL,
        title: String = "Feature Board"
    ) {
        self.init(appShortName: appShortName, apiKey: apiKey, baseURL: baseURL, title: title, initialTab: .open)
    }

    public init(
        apiKey: String,
        baseURL: URL = FeatureBerryConfiguration.defaultBaseURL,
        title: String = "Feature Board"
    ) {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.appShortName = "sdk-\(key)"
        self.apiKey = key
        self.baseURL = baseURL
        self.title = title
        self.initialTab = .open
    }

    public init(
        apiKey: String,
        baseURL: URL = FeatureBerryConfiguration.defaultBaseURL,
        title: String = "Feature Board",
        initialTab: FeatureBerryFeatureBoardInitialTab
    ) {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.appShortName = "sdk-\(key)"
        self.apiKey = key
        self.baseURL = baseURL
        self.title = title
        self.initialTab = initialTab
    }

    public init(
        appShortName: String,
        apiKey: String,
        baseURL: URL = FeatureBerryConfiguration.defaultBaseURL,
        title: String = "Feature Board",
        initialTab: FeatureBerryFeatureBoardInitialTab
    ) {
        self.appShortName = appShortName
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.title = title
        self.initialTab = initialTab
    }

    public init(
        apiKey: String,
        baseURL: URL = FeatureBerryConfiguration.defaultBaseURL,
        title: String = "Feature Board"
    ) {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.appShortName = FeatureBerry.client?.appShortName ?? ""
        self.apiKey = key
        self.baseURL = baseURL
        self.title = title
        self.initialTab = .open
    }

    public init(
        apiKey: String,
        baseURL: URL = FeatureBerryConfiguration.defaultBaseURL,
        title: String = "Feature Board",
        initialTab: FeatureBerryFeatureBoardInitialTab
    ) {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.appShortName = FeatureBerry.client?.appShortName ?? ""
        self.apiKey = key
        self.baseURL = baseURL
        self.title = title
        self.initialTab = initialTab
    }

    public var body: some View {
        Button(title) { isPresented = true }
        .sheet(isPresented: $isPresented) {
            FeatureBoardView(appShortName: appShortName, apiKey: apiKey, baseURL: baseURL, kind: initialTab.boardKind)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }
}

/// Presents the Feature Board from a UIKit view controller, such as a list selection handler.
@MainActor
public enum FeatureBerryFeatureBoard {
    public static func present(
        from presenter: UIViewController,
        apiKey: String,
        baseURL: URL = FeatureBerryConfiguration.defaultBaseURL
    ) {
        present(
            from: presenter,
            appShortName: FeatureBerry.client?.appShortName ?? "",
            apiKey: apiKey,
            baseURL: baseURL,
            initialTab: .open)
    }

    public static func present(
        from presenter: UIViewController,
        apiKey: String,
        baseURL: URL = FeatureBerryConfiguration.defaultBaseURL,
        initialTab: FeatureBerryFeatureBoardInitialTab
    ) {
        present(
            from: presenter,
            appShortName: FeatureBerry.client?.appShortName ?? "",
            apiKey: apiKey,
            baseURL: baseURL,
            initialTab: initialTab)
    }

    public static func present(
        from presenter: UIViewController,
        appShortName: String,
        apiKey: String,
        baseURL: URL = FeatureBerryConfiguration.defaultBaseURL
    ) {
        present(from: presenter, appShortName: appShortName, apiKey: apiKey, baseURL: baseURL, initialTab: .open)
    }

    public static func present(
        from presenter: UIViewController,
        appShortName: String,
        apiKey: String,
        baseURL: URL = FeatureBerryConfiguration.defaultBaseURL,
        initialTab: FeatureBerryFeatureBoardInitialTab
    ) {
        let controller = UIHostingController(
            rootView: FeatureBoardView(
                appShortName: appShortName, apiKey: apiKey, baseURL: baseURL, kind: initialTab.boardKind))
        controller.modalPresentationStyle = .pageSheet
        if let sheet = controller.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        presenter.present(controller, animated: true)
    }

    static func presentRecordingFeedback(
        in scene: UIWindowScene, context: BoardRecordingContext, apiKey: String
    ) -> Bool {
        guard let window = scene.windows.first(where: { $0.isKeyWindow && !($0 is PassthroughWindow) }),
              var presenter = window.rootViewController else { return false }
        while let presented = presenter.presentedViewController { presenter = presented }
        guard !presenter.isBeingDismissed, !presenter.isBeingPresented else { return false }
        let root = context.isBugReport
            ? AnyView(FeatureBoardBugReportsView(configuration: FeatureBoardConfiguration(
                appShortName: context.appShortName, apiKey: apiKey, baseURL: context.baseURL)))
            : AnyView(FeatureBoardView(
                appShortName: context.appShortName, apiKey: apiKey, baseURL: context.baseURL,
                recordingContext: context))
        let controller = UIHostingController(rootView: root)
        controller.modalPresentationStyle = .pageSheet
        if let sheet = controller.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        presenter.present(controller, animated: true)
        return true
    }
}

@MainActor
struct FeatureBoardStack<Content: View>: View {
    @Environment(\.featureBoardPushed) private var pushed
    @ViewBuilder let content: () -> Content

    var body: some View {
        if pushed {
            content()
        } else {
            NavigationStack { content() }
        }
    }
}

@MainActor
private struct FeatureBoardView: View {
    private enum PendingAction {
        case vote(String)
        case suggest(String, String)
    }

    let appShortName: String
    let apiKey: String
    let baseURL: URL
    let recordingContext: BoardRecordingContext?
    @Environment(\.dismiss) private var dismiss
    @State private var response: FeatureBerryRoadmapResponse?
    @State private var recoveryFeature: FeatureBerryRoadmapFeature?
    @State private var kind: FeatureBoardKind
    @State private var selectedFeatureID: Int?
    @Environment(\.featureBoardPushed) private var pushed
    @State private var userIsTesting = FeatureBerry.userIsTesting
    @State private var isLoading = true
    @State private var isShowingSuggestion: Bool
    @State private var suggestionName = ""
    @State private var suggestionDescription = ""
    @State private var testerName = ""
    @State private var votedCodewords: Set<String> = []
    @State private var testedCodewords: Set<String> = []
    @State private var reachedCodewords: Set<String> = []
    @State private var errorMessage: String?
    @State private var statusMessage: String?

    init(
        appShortName: String, apiKey: String, baseURL: URL,
        kind: FeatureBoardKind = .featureRequests, recordingContext: BoardRecordingContext? = nil
    ) {
        self.appShortName = appShortName
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.recordingContext = recordingContext
        _kind = State(initialValue: kind)
        _isShowingSuggestion = State(initialValue: false)
    }

    private var client: FeatureBoardClient {
        FeatureBoardClient(configuration: FeatureBoardConfiguration(
            appShortName: appShortName, apiKey: apiKey, baseURL: baseURL))
    }

    private var features: [FeatureBerryRoadmapFeature] {
        kind.features(in: response?.features ?? [])
    }

    var body: some View {
        FeatureBoardStack {
            VStack(spacing: 0) {
            if !pushed {
            HStack {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.title3.weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Close")

                Spacer()
                Text(kind.title)
                    .font(.title2.bold())
                Spacer()

                if kind == .featureRequests {
                    Button {
                        isShowingSuggestion = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.title2.weight(.medium))
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Suggest a feature")
                } else {
                    Color.clear.frame(width: 44, height: 44)
                }
            }
            .padding(.horizontal)
            }

            if isLoading {
                Spacer()
                ProgressView("Loading features")
                Spacer()
            } else if let errorMessage, response == nil {
                ContentUnavailableView(errorMessage, systemImage: "wifi.exclamationmark")
                Spacer()
            } else if features.isEmpty {
                ContentUnavailableView(kind.emptyTitle, systemImage: "lightbulb")
                Spacer()
            } else {
                List(features) { feature in
                    FeatureBoardRow(
                        feature: feature,
                        hasVoted: feature.hasVoted || votedCodewords.contains(feature.codeword ?? ""),
                        hasTested: feature.boardTab == .testing && testedCodewords.contains(
                            feature.codeword?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""),
                        hasReached: reachedCodewords.contains(
                            feature.codeword?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""),
                        onVote: { vote(feature) },
                        onOpen: { selectedFeatureID = feature.id })
                    .listRowSeparator(.visible)
                }
                .listStyle(.plain)
                .refreshable { await loadFeatures() }
            }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if kind != .updates { testingFooter }
            }
            .navigationBarBackButtonHidden(!pushed)
            .navigationTitle(pushed ? kind.title : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if pushed, kind == .featureRequests {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { isShowingSuggestion = true } label: { Image(systemName: "plus") }
                            .accessibilityLabel("Suggest a feature")
                    }
                }
            }
            .navigationDestination(item: $selectedFeatureID) { id in
                if let feature = (recoveryFeature?.id == id ? recoveryFeature : nil)
                    ?? response?.features.first(where: { $0.id == id }) {
                    FeatureBoardDetail(
                        feature: feature, appShortName: appShortName, apiKey: apiKey,
                        baseURL: baseURL,
                        hasReached: reachedCodewords.contains(
                            feature.codeword?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""),
                        onRecordingStarted: { dismiss() },
                        onTested: { codeword, vendorId in
                            let store = TestedFeatures(appShortName: appShortName, baseURL: baseURL, vendorId: vendorId)
                            store.markTested(codeword)
                            testedCodewords = store.codewords
                        })
                }
            }
        }
        .task {
            userIsTesting = FeatureBerry.userIsTesting
            loadIdentityAndProgress()
            await FeatureBerrySessionManager.shared.recoverBoardSession(
                appShortName: appShortName, apiKey: apiKey, baseURL: baseURL)
            await loadFeatures()
            let context = recordingContext ?? FeatureBerrySessionManager.shared.boardContext
            if let context, !context.isBugReport,
               context.appShortName == appShortName, context.baseURL == baseURL,
               FeatureBerrySessionManager.shared.boardAwaitingFeedback {
                let feature = response?.features.first(where: { feature in
                    let codeword = feature.codeword?.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard codeword == context.codeword else { return false }
                    return context.featureId == nil || feature.id == context.featureId
                }) ?? FeatureBerryRoadmapFeature(pendingRecording: context)
                recoveryFeature = feature
                kind = .testing
                selectedFeatureID = feature.id
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: FeatureBerry.userIsTestingChangedNotification)) { _ in
            userIsTesting = FeatureBerry.userIsTesting
        }
        .onReceive(NotificationCenter.default.publisher(for: FeatureBerry.featureReachedNotification)) { notification in
            if let codeword = notification.object as? String {
                reachedCodewords.insert(codeword.trimmingCharacters(in: .whitespacesAndNewlines))
            } else {
                loadIdentityAndProgress()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: FeatureBerry.flagsDidUpdate)) { _ in
            loadIdentityAndProgress()
        }
        .sheet(isPresented: $isShowingSuggestion) {
            suggestionForm
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .alert("Feature Board", isPresented: Binding(
            get: { errorMessage != nil || statusMessage != nil },
            set: { if !$0 { errorMessage = nil; statusMessage = nil } })) {
                Button("OK") { errorMessage = nil; statusMessage = nil }
            } message: {
                Text(errorMessage ?? statusMessage ?? "")
            }
    }

    private var testingFooter: some View {
        HStack {
            testerIdentity(kind == .testing ? (userIsTesting ? "Trying" : "Try") : "Voting")
            Spacer()
            if kind == .testing {
                Toggle("Testing", isOn: Binding(
                    get: { userIsTesting },
                    set: { value in
                        Task {
                            await FeatureBerry.setUserIsTesting(value)
                            userIsTesting = FeatureBerry.userIsTesting
                            refreshTesterName()
                        }
                    }
                ))
                .labelsHidden()
            }
        }
        .foregroundStyle(.white)
        .tint(.pink)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(Color.black.ignoresSafeArea(edges: .bottom))
    }

    /// The name is only shown after the user has accepted one, and can't be changed.
    private func testerIdentity(_ prefix: String) -> some View {
        HStack {
            Text(testerName.isEmpty ? prefix : "\(prefix) as")
            if !testerName.isEmpty {
                Text(testerName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityLabel("Tester name: \(testerName)")
            }
        }
    }

    private func refreshTesterName() {
        if let identity = try? FeatureBerryIdentity.current(appShortName: appShortName) {
            testerName = identity.testerName
        }
    }

    /// Asks the user to accept a name on their first action; returns nil if they cancel.
    private func acceptedIdentity() async -> FeatureBerryUserIdentity? {
        do {
            let identity = try await FeatureBerryIdentity.acceptedIdentity(appShortName: appShortName)
            if let identity { testerName = identity.testerName }
            return identity
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    private var suggestionForm: some View {
        NavigationStack {
            Form {
                TextField("Feature name", text: $suggestionName)
                    .textInputAutocapitalization(.sentences)
                TextField("Description (optional)", text: $suggestionDescription, axis: .vertical)
                    .lineLimit(3...6)
            }
            .navigationTitle("Suggest a Feature")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                if !testerName.isEmpty {
                    testerIdentity("Suggesting")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(.white)
                        .padding()
                        .background(Color.black.ignoresSafeArea(edges: .bottom))
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { isShowingSuggestion = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Submit") { submitSuggestion() }
                        .disabled(suggestionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func loadIdentityAndProgress() {
        do {
            let identity = try FeatureBerryIdentity.current(appShortName: appShortName)
            let reached = ReachedFeatures(
                appShortName: appShortName, baseURL: baseURL, vendorId: identity.vendorId,
                defaults: FeatureBerry.flagDefaults)
            let tested = TestedFeatures(appShortName: appShortName, baseURL: baseURL, vendorId: identity.vendorId)
            try FeatureBoardProgressMigration.migrate(
                appShortName: appShortName, baseURL: baseURL, identity: identity,
                defaults: FeatureBerry.flagDefaults)
            reachedCodewords = reached.codewords
            reachedCodewords.formUnion(response?.features.compactMap { feature in
                let codeword = feature.codeword?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return !codeword.isEmpty
                    && FeatureBerry.isLocallyReached(
                        appShortName: appShortName, baseURL: baseURL, codeword: codeword)
                    ? codeword : nil
            } ?? [])
            testedCodewords = tested.codewords
            testerName = identity.testerName
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadFeatures() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let identity = try FeatureBerryIdentity.current(appShortName: appShortName)
            response = try await client.fetchFeatures(identity: identity)
            reachedCodewords = ReachedFeatures(
                appShortName: appShortName, baseURL: baseURL, vendorId: identity.vendorId,
                defaults: FeatureBerry.flagDefaults).codewords
            if let response {
                FeatureBoardSDK.shared.updateCounts(response, configuration: FeatureBoardConfiguration(
                    appShortName: appShortName, apiKey: apiKey, baseURL: baseURL))
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func vote(_ feature: FeatureBerryRoadmapFeature) {
        guard let codeword = feature.codeword?.trimmingCharacters(in: .whitespacesAndNewlines),
              !codeword.isEmpty
        else {
            errorMessage = "Voting is not available for this feature."
            return
        }
        Task { await performPendingAction(.vote(codeword)) }
    }

    private func submitSuggestion() {
        let name = suggestionName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let action = PendingAction.suggest(name, suggestionDescription.trimmingCharacters(in: .whitespacesAndNewlines))
        isShowingSuggestion = false
        Task { await performPendingAction(action) }
    }

    private func performPendingAction(_ pendingAction: PendingAction) async {
        do {
            guard let identity = await acceptedIdentity() else { return }
            switch pendingAction {
            case let .vote(codeword):
                try await client.vote(identity: identity, codeword: codeword)
                votedCodewords.insert(codeword)
                await loadFeatures()
                statusMessage = "Your vote has been recorded."
            case let .suggest(name, description):
                try await client.suggest(FeatureBerryFeatureSuggestion(
                    appShortName: appShortName,
                    title: name,
                    description: description.isEmpty ? nil : description),
                    identity: identity)
                suggestionName = ""
                suggestionDescription = ""
                statusMessage = "Thanks for your suggestion!"
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

@MainActor
struct FeatureBoardDetail: View {
    let feature: FeatureBerryRoadmapFeature
    let appShortName: String
    let apiKey: String
    let baseURL: URL
    let hasReached: Bool
    let onRecordingStarted: () -> Void
    let onTested: (String, String) -> Void

    @State private var feedback = ""
    @State private var addVideo = false
    @State private var showRecordingConfirmation = false
    @State private var isRecoveringRecording = false
    @State private var isSubmitting = false
    @State private var isFeedbackSubmitted = false
    @State private var message: String?
    @ObservedObject private var sessionManager = FeatureBerrySessionManager.shared

    init(
        feature: FeatureBerryRoadmapFeature, appShortName: String, apiKey: String, baseURL: URL,
        hasReached: Bool, onRecordingStarted: @escaping () -> Void, onTested: @escaping (String, String) -> Void
    ) {
        self.feature = feature
        self.appShortName = appShortName
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.hasReached = hasReached
        self.onRecordingStarted = onRecordingStarted
        self.onTested = onTested
    }

    private var codeword: String {
        feature.codeword?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var pendingRecording: BoardRecordingContext? {
        guard sessionManager.boardAwaitingFeedback, let context = sessionManager.boardContext,
              context.appShortName == appShortName, context.baseURL == baseURL,
              context.codeword == codeword else { return nil }
        return context
    }

    private var canSubmitFeedback: Bool {
        BoardFeedbackAccess.canSubmit(
            hasReached: hasReached, recoveringRecording: pendingRecording != nil || isRecoveringRecording)
    }

    var body: some View {
        Form {
            Section {
                if let description = feature.description, !description.isEmpty {
                    Text(description)
                }
                LabeledContent("Votes", value: String(feature.voteCount))
            }
            FeatureBoardMediaSection(attachments: feature.attachments, baseURL: baseURL)
            if feature.id > 0 && feature.boardTab != .testing {
                FeatureBoardCommentsSection(
                    featureID: feature.id, isBug: feature.isBug,
                    configuration: FeatureBoardConfiguration(
                        appShortName: appShortName, apiKey: apiKey, baseURL: baseURL))
            }
            if !feature.isBug && (feature.boardTab == .testing || pendingRecording != nil) {
                Section("Feedback") {
                    TextField("Share your feedback", text: $feedback, axis: .vertical)
                        .lineLimit(4...8)
                        .disabled(pendingRecording?.testRecordId != nil || isFeedbackSubmitted)
                    if pendingRecording?.testRecordId != nil {
                        Text("Feedback was submitted. Retry to finish uploading the video.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if isFeedbackSubmitted {
                        Text("Feedback submitted")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if pendingRecording != nil {
                        HStack {
                            Text("Attach video")
                            Spacer()
                            if let duration = sessionManager.boardVideoDuration {
                                Label(duration, systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            } else {
                                Text("No video captured").foregroundStyle(.secondary)
                            }
                        }
                        Button("Remove video", role: .destructive) {
                            Task {
                                let submitted = pendingRecording?.testRecordId != nil
                                let vendorId = pendingRecording?.vendorId
                                await sessionManager.cancelSession()
                                if submitted {
                                    do {
                                        let identity = try FeatureBerryIdentity.current(appShortName: appShortName)
                                        onTested(codeword, vendorId ?? identity.vendorId)
                                        SubmittedFeatureFeedback(
                                            appShortName: appShortName,
                                            baseURL: baseURL,
                                            vendorId: vendorId ?? identity.vendorId
                                        ).setFeedback(feedback, for: codeword)
                                        isFeedbackSubmitted = true
                                        message = "Your feedback was submitted without the video."
                                    } catch {
                                        message = error.localizedDescription
                                    }
                                }
                            }
                        }
                        .disabled(isSubmitting)
                    } else {
                        Toggle("Add Video", isOn: Binding(
                            get: { addVideo },
                            set: { value in
                                if value && !hasReached {
                                    message = "Use this feature in the app with Testing turned on; it is marked reached automatically. Then you can record feedback."
                                    return
                                }
                                addVideo = value
                                if value { showRecordingConfirmation = true }
                            }))
                        .disabled(codeword.isEmpty || isSubmitting)
                    }
                    if codeword.isEmpty {
                        Text("Feedback is unavailable for this feature.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        guard !isFeedbackSubmitted else { return }
                        if canSubmitFeedback {
                            Task { await submitFeedback() }
                        } else {
                            message = "Use this feature in the app with Testing turned on; it is marked reached automatically. Then you can submit feedback."
                        }
                    } label: {
                        Label("Submit feedback", systemImage: canSubmitFeedback ? "paperplane" : "lock")
                    }
                        .disabled(codeword.isEmpty || isSubmitting || isFeedbackSubmitted)
                }
            }
        }
        .navigationTitle(feature.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let context = pendingRecording {
                isRecoveringRecording = true
                feedback = context.feedback
                isFeedbackSubmitted = context.testRecordId != nil
            } else if feedback.isEmpty,
                      let identity = try? FeatureBerryIdentity.current(appShortName: appShortName) {
                let storedFeedback = SubmittedFeatureFeedback(
                    appShortName: appShortName,
                    baseURL: baseURL,
                    vendorId: identity.vendorId
                ).feedback(for: codeword)
                if let storedFeedback {
                    feedback = storedFeedback
                    isFeedbackSubmitted = true
                }
            }
        }
        .alert("Record your session?", isPresented: $showRecordingConfirmation) {
            Button("Cancel", role: .cancel) { addVideo = false }
            Button("Start recording") { Task { await startRecording() } }
        } message: {
            Text("We will record your session. Please reproduce the bug, even if it crashes the app, then press Stop at the top of the screen when you are done.")
        }
        .alert("Feature Board", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) {
            Button("OK") { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private func submitFeedback() async {
        guard !isSubmitting, !codeword.isEmpty, canSubmitFeedback else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            guard let identity = try await FeatureBerryIdentity.acceptedIdentity(appShortName: appShortName) else {
                return
            }
            let recordingVendorId = pendingRecording?.vendorId
            if pendingRecording != nil {
                try await sessionManager.submitBoardRecording(feedback: feedback)
            } else {
                let client = FeatureBerryClient(configuration: .init(apiKey: apiKey, baseURL: baseURL))
                let telemetry = await FeatureBerryDeviceTelemetry.collect()
                let result = BoardRecordingContext(
                    appShortName: appShortName, baseURL: baseURL, codeword: codeword,
                    email: "", feedback: feedback, testerName: identity.testerName,
                    vendorId: identity.vendorId).result(identity: identity)
                try await client.submitTestResult(result, telemetry: telemetry)
            }
            onTested(codeword, recordingVendorId ?? identity.vendorId)
            SubmittedFeatureFeedback(
                appShortName: appShortName,
                baseURL: baseURL,
                vendorId: recordingVendorId ?? identity.vendorId
            ).setFeedback(feedback, for: codeword)
            isFeedbackSubmitted = true
            addVideo = false
            isRecoveringRecording = false
            message = "Thanks for your feedback!"
        } catch {
            message = error.localizedDescription
        }
    }

    private func startRecording() async {
        guard !isSubmitting, !codeword.isEmpty, hasReached else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            guard let identity = try await FeatureBerryIdentity.acceptedIdentity(appShortName: appShortName) else {
                return
            }
            var context = BoardRecordingContext(
                appShortName: appShortName, baseURL: baseURL, codeword: codeword,
                email: "", feedback: feedback, testerName: identity.testerName, vendorId: identity.vendorId)
            context.featureId = feature.id
            context.featureTitle = feature.title
            try await FeatureBerrySessionManager.shared.startBoardRecording(context: context, apiKey: apiKey)
            onRecordingStarted()
        } catch {
            addVideo = false
            message = RecordingStartFailureMessage.message(for: error)
        }
    }
}

@MainActor
private struct FeatureBoardRow: View {
    let feature: FeatureBerryRoadmapFeature
    let hasVoted: Bool
    let hasTested: Bool
    let hasReached: Bool
    let onVote: () -> Void
    let onOpen: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.featureBoardSettingsColors) private var colors

    var body: some View {
        HStack(spacing: 14) {
            if feature.boardTab == .testing {
                Image(systemName: hasReached ? "checkmark.square.fill" : "square")
                    .font(.title2)
                    .foregroundStyle(.pink)
                    .frame(width: 44, height: 44)
                    .accessibilityElement()
                    .accessibilityLabel("\(hasReached ? "Reached" : "Not reached"): \(feature.title)")
            } else {
            Button(action: onVote) {
                VStack(spacing: 8) {
                    Image(systemName: hasVoted ? "checkmark" : "arrow.up")
                        .font(.system(size: 22, weight: .semibold))
                    Text("\(feature.voteCount)")
                        .font(.subheadline.bold())
                        .frame(minWidth: 34, minHeight: 34)
                        .background(.black.opacity(0.18), in: Circle())
                }
                .foregroundStyle(.white)
                .frame(width: 82, height: 82)
                .background(Color(red: 0.94, green: 0.16, blue: 0.35), in: RoundedRectangle(cornerRadius: 22))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                hasVoted
                    ? "You voted for \(feature.title), \(feature.voteCount) votes"
                    : "Vote for \(feature.title), \(feature.voteCount) votes")
            }

            Button(action: onOpen) { rowContent }
                .buttonStyle(.plain)
        }
        .padding(.vertical, 8)
    }

    private var rowContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(feature.title)
                    .font(.headline)
                    .lineLimit(2)
                    .foregroundStyle(.primary)
                if hasTested {
                    Image(systemName: "envelope.fill")
                        .foregroundStyle(.green)
                        .accessibilityLabel("Feedback sent")
                }
                if feature.unreadAdminCommentCount > 0 {
                    UnreadBadge(count: feature.unreadAdminCommentCount)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .foregroundStyle(colors.chevron(for: colorScheme))
            }
            if let description = feature.description, !description.isEmpty {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

}

#endif
