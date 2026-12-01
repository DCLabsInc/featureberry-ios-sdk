#if canImport(SwiftUI) && canImport(UIKit) && canImport(ReplayKit)
import Combine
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
            countsConfiguration = nil
            errorMessage = FeatureBerryError.featureFlagsNotConfigured.localizedDescription
            return
        }
        if countsConfiguration != configuration {
            featureRequestCount = 0
            testFeatureCount = 0
            updatesCount = 0
            countsConfiguration = configuration
        }
        do {
            let response = try await FeatureBoardClient(configuration: configuration).fetchFeatures()
            guard !Task.isCancelled, generation == requestGeneration, Self.configuration == configuration else { return }
            updateCounts(response, configuration: configuration)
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

    public init(
        iconLight: Color? = nil, iconDark: Color? = nil, textLight: Color? = nil, textDark: Color? = nil,
        countLight: Color? = nil, countDark: Color? = nil
    ) {
        self.iconLight = iconLight
        self.iconDark = iconDark
        self.textLight = textLight
        self.textDark = textDark
        self.countLight = countLight
        self.countDark = countDark
    }

    func icon(for scheme: ColorScheme) -> Color? { scheme == .dark ? iconDark : iconLight }
    func text(for scheme: ColorScheme) -> Color? { scheme == .dark ? textDark : textLight }
    func count(for scheme: ColorScheme) -> Color? { scheme == .dark ? countDark : countLight }
}

private struct FeatureBoardSettingsColorsKey: EnvironmentKey {
    static let defaultValue = FeatureBoardSettingsColors()
}

extension EnvironmentValues {
    var featureBoardSettingsColors: FeatureBoardSettingsColors {
        get { self[FeatureBoardSettingsColorsKey.self] }
        set { self[FeatureBoardSettingsColorsKey.self] = newValue }
    }
}

extension View {
    /// Sets the icon, text and count-number colors of the Feature Board settings rows for light and dark mode.
    public func featureBoardSettingsColors(_ colors: FeatureBoardSettingsColors) -> some View {
        environment(\.featureBoardSettingsColors, colors)
    }

    public func featureBoardSettingsColors(
        iconLight: Color? = nil, iconDark: Color? = nil, textLight: Color? = nil, textDark: Color? = nil,
        countLight: Color? = nil, countDark: Color? = nil
    ) -> some View {
        featureBoardSettingsColors(FeatureBoardSettingsColors(
            iconLight: iconLight, iconDark: iconDark, textLight: textLight, textDark: textDark,
            countLight: countLight, countDark: countDark))
    }
}

/// A native settings section for reporting bugs and opening the Feature Board.
@MainActor
public struct FeatureBoardSettingsSection: View {
    private let title: String
    @State private var sdk = FeatureBoardSDK.shared
    @State private var sheetDestination: FeatureBoardSDK.Destination?

    public init(title: String = "XXX") {
        self.title = title
    }

    public var body: some View {
        @Bindable var sdk = sdk
        Section {
            FeatureBoardSettingsRow(title: "Report a bug", systemImage: "ladybug", count: nil) {
                open(.reportBug)
            }
            FeatureBoardSettingsRow(title: "Feature requests", systemImage: "lightbulb", count: sdk.featureRequestCount) {
                open(.featureRequests)
            }
            FeatureBoardSettingsRow(
                title: sdk.isTestMode ? "Testing new features" : "Test new features",
                systemImage: sdk.isTestMode ? "flask.fill" : "flask",
                count: sdk.testFeatureCount
            ) {
                open(.testFeatures)
            }
            FeatureBoardSettingsRow(title: "Updates", systemImage: "sparkles", count: sdk.updatesCount) {
                open(.updates)
            }
        } header: {
            Text(title)
        } footer: {
            Text("Powered by 🍓FeatureBerry")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
                .padding(.bottom, 8)
        }
        .task { await sdk.refreshCounts() }
        .onReceive(NotificationCenter.default.publisher(for: FeatureBerry.configurationChangedNotification)) { _ in
            Task { await sdk.refreshCounts() }
        }
        .onChange(of: sdk.destination) { _, destination in
            if destination == nil {
                sheetDestination = nil
            } else if sheetDestination == nil {
                sheetDestination = destination
            }
        }
        .sheet(item: Binding(
            get: { sheetDestination },
            set: { destination in
                if let destination { sheetDestination = destination }
            }
        ), onDismiss: {
            sheetDestination = nil
            sdk.dismissDestination()
            Task { await sdk.refreshCounts() }
        }) { _ in
            if let destination = sheetDestination {
                if let configuration = FeatureBoardSDK.configuration {
                    Group {
                        if destination == .reportBug {
                            FeatureBoardBugReportsView(configuration: configuration)
                        } else {
                            FeatureBoardView(
                                appShortName: configuration.appShortName,
                                apiKey: configuration.apiKey,
                                baseURL: configuration.baseURL,
                                kind: destination.kind)
                        }
                    }
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                } else {
                    Text(FeatureBerryError.featureFlagsNotConfigured.localizedDescription)
                }
            }
        }
        .alert("Feature Board", isPresented: Binding(
            get: { sdk.errorMessage != nil },
            set: { if !$0 { sdk.clearError() } }
        )) {
            Button("OK") { sdk.clearError() }
        } message: {
            Text(sdk.errorMessage ?? "")
        }
    }

    private func open(_ destination: FeatureBoardSDK.Destination) {
        guard sheetDestination == nil else { return }
        guard FeatureBoardSDK.configuration != nil else {
            sdk.dismissDestination()
            sdk.errorMessage = FeatureBerryError.featureFlagsNotConfigured.localizedDescription
            sheetDestination = nil
            return
        }
        switch destination {
        case .reportBug: sdk.openReportBug()
        case .featureRequests: sdk.openFeatureRequests()
        case .testFeatures: sdk.openTestFeatures()
        case .updates: sdk.openUpdates()
        }
        sheetDestination = destination
    }
}

@MainActor
private struct FeatureBoardSettingsRow: View {
    let title: String
    let systemImage: String
    let count: Int?
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.featureBoardSettingsColors) private var colors

    var body: some View {
        Button(action: action) {
            HStack {
                Label {
                    Text(title).foregroundStyle(colors.text(for: colorScheme) ?? .primary)
                } icon: {
                    Image(systemName: systemImage).foregroundStyle(colors.icon(for: colorScheme) ?? .accentColor)
                }
                Spacer()
                if let count, count > 0 {
                    Text("\(count)")
                        .font(.subheadline)
                        .foregroundStyle(colors.count(for: colorScheme) ?? .secondary)
                }
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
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
        let controller = UIHostingController(rootView: FeatureBoardView(
            appShortName: context.appShortName, apiKey: apiKey, baseURL: context.baseURL,
            recordingContext: context))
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
    @State private var navigationPath: [Int] = []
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
        NavigationStack(path: $navigationPath) {
            VStack(spacing: 0) {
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
                        onOpen: { navigationPath.append(feature.id) })
                    .listRowSeparator(.visible)
                }
                .listStyle(.plain)
                .refreshable { await loadFeatures() }
            }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if kind != .updates { testingFooter }
            }
            .navigationBarBackButtonHidden()
            .navigationDestination(for: Int.self) { id in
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
            if let context, context.appShortName == appShortName, context.baseURL == baseURL,
               FeatureBerrySessionManager.shared.boardAwaitingFeedback {
                let feature = response?.features.first(where: { feature in
                    let codeword = feature.codeword?.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard codeword == context.codeword else { return false }
                    return context.featureId == nil || feature.id == context.featureId
                }) ?? FeatureBerryRoadmapFeature(pendingRecording: context)
                recoveryFeature = feature
                kind = .testing
                navigationPath = [feature.id]
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: FeatureBerry.userIsTestingChangedNotification)) { _ in
            userIsTesting = FeatureBerry.userIsTesting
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
            testerIdentity(kind == .testing ? "Testing" : "Voting")
            Spacer()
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
            let reached = ReachedFeatures(appShortName: appShortName, baseURL: baseURL, vendorId: identity.vendorId)
            let tested = TestedFeatures(appShortName: appShortName, baseURL: baseURL, vendorId: identity.vendorId)
            try FeatureBoardProgressMigration.migrate(appShortName: appShortName, baseURL: baseURL, identity: identity)
            reachedCodewords = reached.codewords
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
                appShortName: appShortName, baseURL: baseURL, vendorId: identity.vendorId).codewords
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
                if let status = feature.status { LabeledContent("Status", value: status) }
                if let horizon = feature.horizon { LabeledContent("Horizon", value: horizon) }
                if let priority = feature.priority { LabeledContent("Priority", value: String(priority)) }
                LabeledContent("Votes", value: String(feature.voteCount))
            }
            if feature.id > 0 && (feature.isBug || feature.boardTab == .open) {
                FeatureBoardCommentsSection(
                    featureID: feature.id, isBug: feature.isBug,
                    configuration: FeatureBoardConfiguration(
                        appShortName: appShortName, apiKey: apiKey, baseURL: baseURL))
            }
            if !feature.isBug && (feature.boardTab == .testing || pendingRecording != nil) {
                Section("Feedback") {
                    TextField("Share your feedback", text: $feedback, axis: .vertical)
                        .lineLimit(4...8)
                        .disabled(pendingRecording?.testRecordId != nil)
                    if pendingRecording?.testRecordId != nil {
                        Text("Feedback was submitted. Retry to finish uploading the video.")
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
                                        feedback = ""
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
                        if canSubmitFeedback {
                            Task { await submitFeedback() }
                        } else {
                            message = "Use this feature in the app with Testing turned on; it is marked reached automatically. Then you can submit feedback."
                        }
                    } label: {
                        Label("Submit feedback", systemImage: canSubmitFeedback ? "paperplane" : "lock")
                    }
                        .disabled(codeword.isEmpty || isSubmitting)
                }
            }
        }
        .navigationTitle(feature.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let context = pendingRecording {
                isRecoveringRecording = true
                feedback = context.feedback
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
            feedback = ""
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
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .foregroundStyle(.secondary)
            }
            if let description = feature.description, !description.isEmpty {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let status = feature.horizon ?? feature.status {
                Text(status)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(statusBackground(status), in: Capsule())
                    .foregroundStyle(statusForeground(status))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func statusBackground(_ status: String) -> Color {
        let value = status.lowercased()
        if value.contains("progress") { return Color.blue.opacity(0.16) }
        if value.contains("testing") { return Color.yellow.opacity(0.22) }
        if value.contains("shipped") || value.contains("closed") { return Color.green.opacity(0.16) }
        return Color.gray.opacity(0.16)
    }

    private func statusForeground(_ status: String) -> Color {
        let value = status.lowercased()
        if value.contains("progress") { return .blue }
        if value.contains("testing") { return .pink }
        if value.contains("shipped") || value.contains("closed") { return .green }
        return .secondary
    }
}

#endif
