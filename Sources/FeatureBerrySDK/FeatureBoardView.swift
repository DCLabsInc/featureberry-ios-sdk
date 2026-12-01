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
    public private(set) var errorMessage: String?
    /// Nil until the current configuration has successfully fetched its unread count.
    public private(set) var unreadAdminCommentCount: Int? {
        didSet {
            if oldValue != unreadAdminCommentCount {
                NotificationCenter.default.post(name: FeatureBerry.newAdminCommentChangedNotification, object: nil)
            }
        }
    }
    public var hasNewAdminComment: Bool { (unreadAdminCommentCount ?? 0) > 0 }
    public private(set) var unreadAdminCommentErrorMessage: String?

    enum Destination: String, Identifiable {
        case reportBug, featureRequests, testFeatures
        var id: String { rawValue }
    }
    var destination: Destination?
    @ObservationIgnored private var testingObserver: AnyCancellable?
    @ObservationIgnored private var requestGeneration = 0
    @ObservationIgnored private var countsConfiguration: FeatureBoardConfiguration?
    @ObservationIgnored private var unreadConfiguration: FeatureBoardConfiguration?
    @ObservationIgnored private var unreadRequestGeneration = 0
    @ObservationIgnored private var configurationObserver: AnyCancellable?
    @ObservationIgnored private var foregroundObserver: AnyCancellable?

    private init() {
        testingObserver = NotificationCenter.default.publisher(for: FeatureBerry.userIsTestingChangedNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.testingMode = FeatureBerry.userIsTesting
                }
            }
        configurationObserver = NotificationCenter.default.publisher(for: FeatureBerry.configurationChangedNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.resetUnreadState()
                    Task { await self?.refreshUnreadAdminComments() }
                }
            }
        foregroundObserver = NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard Self.configuration != nil else { return }
                    Task { await self?.refreshUnreadAdminComments() }
                }
            }
    }

    public func openReportBug() { open(.reportBug) }
    public func openFeatureRequests() { open(.featureRequests) }
    public func openTestFeatures() { open(.testFeatures) }

    private func open(_ destination: Destination) {
        guard Self.configuration != nil else {
            errorMessage = FeatureBerryError.featureFlagsNotConfigured.localizedDescription
            return
        }
        self.destination = destination
    }

    static var configuration: FeatureBoardConfiguration? {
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
            countsConfiguration = nil
            errorMessage = FeatureBerryError.featureFlagsNotConfigured.localizedDescription
            return
        }
        if countsConfiguration != configuration {
            featureRequestCount = 0
            testFeatureCount = 0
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
        featureRequestCount = response.features.filter { !$0.isBug && $0.boardTab == .open }.count
        testFeatureCount = response.features.filter { !$0.isBug && $0.boardTab == .testing }.count
    }

    /// Refreshes unread admin comments on this device's submitted features and bugs.
    /// Check `unreadAdminCommentErrorMessage` if the request fails.
    public func refreshUnreadAdminComments() async {
        await refreshUnreadAdminComments { configuration in
            let identity = try FeatureBerryIdentity.current(appShortName: configuration.appShortName)
            return try await FeatureBoardDiscussionClient(configuration: configuration)
                .fetchUnreadAdminComments(identity: identity)
        }
    }

    func refreshUnreadAdminComments(
        fetch: (FeatureBoardConfiguration) async throws -> Int
    ) async {
        unreadRequestGeneration += 1
        let generation = unreadRequestGeneration
        guard let configuration = Self.configuration else {
            unreadConfiguration = nil
            unreadAdminCommentCount = nil
            unreadAdminCommentErrorMessage = FeatureBerryError.featureFlagsNotConfigured.localizedDescription
            return
        }
        if unreadConfiguration != configuration {
            unreadConfiguration = configuration
            unreadAdminCommentCount = nil
            unreadAdminCommentErrorMessage = nil
        }
        do {
            let count = try await fetch(configuration)
            guard !Task.isCancelled, generation == unreadRequestGeneration, Self.configuration == configuration else { return }
            unreadAdminCommentErrorMessage = nil
            unreadAdminCommentCount = count
        } catch {
            guard !Task.isCancelled, generation == unreadRequestGeneration, Self.configuration == configuration else { return }
            unreadAdminCommentErrorMessage = error.localizedDescription
        }
    }

    private func resetUnreadState() {
        unreadRequestGeneration += 1
        unreadConfiguration = nil
        unreadAdminCommentCount = nil
        unreadAdminCommentErrorMessage = nil
    }

    fileprivate func clearError() { errorMessage = nil }
}

public extension FeatureBerry {
    /// Whether this device has unread admin comments on its submitted features or bugs.
    static var newAdminComment: Bool { FeatureBoardSDK.shared.hasNewAdminComment }
    /// Posted on the main actor when the unread admin-comment count changes.
    static let newAdminCommentChangedNotification = Notification.Name("FeatureBerry.newAdminCommentChanged")
}

/// A native settings section for reporting bugs and opening the Feature Board.
@MainActor
public struct FeatureBoardSettingsSection: View {
    private let title: String
    @State private var sdk = FeatureBoardSDK.shared

    public init(title: String = "XXX") {
        self.title = title
    }

    public var body: some View {
        @Bindable var sdk = sdk
        Section(title) {
            FeatureBoardSettingsRow(title: "Report a bug", systemImage: "ladybug", count: nil) {
                sdk.openReportBug()
            }
            FeatureBoardSettingsRow(title: "Feature requests", systemImage: "lightbulb", count: sdk.featureRequestCount) {
                sdk.openFeatureRequests()
            }
            FeatureBoardSettingsRow(
                title: sdk.isTestMode ? "Testing new features" : "Test new features",
                systemImage: sdk.isTestMode ? "flask.fill" : "flask",
                count: sdk.testFeatureCount
            ) {
                sdk.openTestFeatures()
            }
        }
        .task { await sdk.refreshCounts() }
        .onReceive(NotificationCenter.default.publisher(for: FeatureBerry.configurationChangedNotification)) { _ in
            Task { await sdk.refreshCounts() }
        }
        .sheet(item: $sdk.destination, onDismiss: {
            Task { await sdk.refreshCounts() }
        }) { destination in
            if let configuration = FeatureBoardSDK.configuration {
                Group {
                    if destination == .reportBug {
                        FeatureBoardBugReportsView(configuration: configuration)
                    } else {
                        FeatureBoardView(
                            appShortName: configuration.appShortName,
                            apiKey: configuration.apiKey,
                            baseURL: configuration.baseURL,
                            initialTab: destination == .testFeatures ? .testing : .open)
                    }
                }
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            } else {
                Text(FeatureBerryError.featureFlagsNotConfigured.localizedDescription)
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
}

@MainActor
private struct FeatureBoardSettingsRow: View {
    let title: String
    let systemImage: String
    let count: Int?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: systemImage)
                    .foregroundStyle(.primary)
                Spacer()
                if let count, count > 0 {
                    Text("\(count)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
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
            FeatureBoardView(appShortName: appShortName, apiKey: apiKey, baseURL: baseURL, initialTab: initialTab)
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
                appShortName: appShortName, apiKey: apiKey, baseURL: baseURL, initialTab: initialTab))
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
    @State private var selectedTab: FeatureBoardTab
    @State private var navigationPath: [Int] = []
    @State private var userIsTesting = FeatureBerry.userIsTesting
    @State private var isLoading = true
    @State private var isShowingSuggestion: Bool
    @State private var suggestionName = ""
    @State private var suggestionDescription = ""
    @AppStorage private var testerName: String
    @State private var votedCodewords: Set<String> = []
    @State private var testedCodewords: Set<String> = []
    @State private var reachedCodewords: Set<String> = []
    @State private var errorMessage: String?
    @State private var statusMessage: String?

    init(
        appShortName: String, apiKey: String, baseURL: URL,
        initialTab: FeatureBerryFeatureBoardInitialTab = .open, recordingContext: BoardRecordingContext? = nil
    ) {
        self.appShortName = appShortName
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.recordingContext = recordingContext
        _selectedTab = State(initialValue: initialTab.boardTab)
        _isShowingSuggestion = State(initialValue: false)
        _testerName = AppStorage(wrappedValue: "", FeatureBerryIdentity.usernameKey)
    }

    private var client: FeatureBoardClient {
        FeatureBoardClient(configuration: FeatureBoardConfiguration(
            appShortName: appShortName, apiKey: apiKey, baseURL: baseURL))
    }

    private var features: [FeatureBerryRoadmapFeature] {
        response?.features.filter { !$0.isBug && $0.boardTab == selectedTab } ?? []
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
                Text("Feature Board")
                    .font(.title2.bold())
                Spacer()

                Button {
                    isShowingSuggestion = true
                } label: {
                    Image(systemName: "plus")
                        .font(.title2.weight(.medium))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Suggest a feature")
            }
            .padding(.horizontal)

            Picker("Feature status", selection: $selectedTab) {
                Text("Open (\(count(.open)))").tag(FeatureBoardTab.open)
                Text("Testing (\(count(.testing)))").tag(FeatureBoardTab.testing)
                Text("Closed (\(count(.closed)))").tag(FeatureBoardTab.closed)
            }
            .pickerStyle(.segmented)
            .padding()

            if isLoading {
                Spacer()
                ProgressView("Loading features")
                Spacer()
            } else if let errorMessage, response == nil {
                ContentUnavailableView(errorMessage, systemImage: "wifi.exclamationmark")
                Spacer()
            } else if features.isEmpty {
                ContentUnavailableView("No features yet", systemImage: "lightbulb")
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
                        onToggleReached: { toggleReached(feature) },
                        onVote: { vote(feature) },
                        onOpen: { navigationPath.append(feature.id) })
                    .listRowSeparator(.visible)
                }
                .listStyle(.plain)
                .refreshable { await loadFeatures() }
            }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                testingFooter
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
                selectedTab = .testing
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
            testerIdentity(selectedTab == .testing ? "Testing as" : "Viewing as")
            Spacer()
            Toggle("Testing", isOn: Binding(
                get: { userIsTesting },
                set: { userIsTesting = $0; FeatureBerry.userIsTesting = $0 }
            ))
            .labelsHidden()
        }
        .foregroundStyle(.white)
        .tint(.pink)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(Color.black.ignoresSafeArea(edges: .bottom))
    }

    private func testerIdentity(_ prefix: String) -> some View {
        HStack {
            Text(prefix)
            Button {
                do {
                    let identity = try FeatureBerryIdentity.current(appShortName: appShortName)
                    testerName = BoardTesterName.generate(
                        excluding: testerName, vendorIdentifier: identity.vendorId)
                } catch {
                    errorMessage = error.localizedDescription
                }
            } label: {
                Text(testerName).underline()
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .accessibilityLabel("Tester name: \(testerName). Tap to change")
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
                testerIdentity("Suggesting as")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(.white)
                    .padding()
                    .background(Color.black.ignoresSafeArea(edges: .bottom))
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

    private func count(_ tab: FeatureBoardTab) -> Int {
        response?.features.filter { !$0.isBug && $0.boardTab == tab }.count ?? 0
    }

    private func loadIdentityAndProgress() {
        do {
            let identity = try FeatureBerryIdentity.current(appShortName: appShortName)
            let reached = ReachedFeatures(appShortName: appShortName, baseURL: baseURL, vendorId: identity.vendorId)
            let tested = TestedFeatures(appShortName: appShortName, baseURL: baseURL, vendorId: identity.vendorId)
            try FeatureBoardProgressMigration.migrate(appShortName: appShortName, baseURL: baseURL, identity: identity)
            reachedCodewords = reached.codewords
            testedCodewords = tested.codewords
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func toggleReached(_ feature: FeatureBerryRoadmapFeature) {
        guard let codeword = feature.codeword?.trimmingCharacters(in: .whitespacesAndNewlines),
              !codeword.isEmpty else { return }
        do {
            let identity = try FeatureBerryIdentity.current(appShortName: appShortName)
            let store = ReachedFeatures(appShortName: appShortName, baseURL: baseURL, vendorId: identity.vendorId)
            store.setReached(!reachedCodewords.contains(codeword), for: codeword)
            reachedCodewords = store.codewords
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
            let identity = try FeatureBerryIdentity.current(appShortName: appShortName)
            switch pendingAction {
            case let .vote(codeword):
                try await client.vote(identity: identity, codeword: codeword)
                votedCodewords.insert(codeword)
                await loadFeatures()
                statusMessage = "Your vote has been recorded."
            case let .suggest(name, description):
                try await client.suggest(FeatureBerryFeatureSuggestion(
                    appShortName: appShortName,
                    apiKey: apiKey,
                    vendorId: identity.vendorId,
                    testerName: identity.testerName,
                    featureName: name,
                    description: description.isEmpty ? nil : description))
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
                    if feature.id > 0 {
                        FeatureBoardCommentsSection(
                            featureID: feature.id,
                            configuration: FeatureBoardConfiguration(
                                appShortName: appShortName, apiKey: apiKey, baseURL: baseURL))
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
                                    message = "Mark this feature as reached using its checkbox in the Testing list before recording feedback."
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
                            message = "Mark this feature as reached using its checkbox in the Testing list before submitting feedback."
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
            let identity = try FeatureBerryIdentity.current(appShortName: appShortName)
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
            let identity = try FeatureBerryIdentity.current(appShortName: appShortName)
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
    let onToggleReached: () -> Void
    let onVote: () -> Void
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            if feature.boardTab == .testing {
                Button(action: onToggleReached) {
                    Image(systemName: hasReached ? "checkmark.square.fill" : "square")
                        .font(.title2)
                        .foregroundStyle(.pink)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .disabled(feature.codeword?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)
                .accessibilityLabel("\(hasReached ? "Reached" : "Not reached"): \(feature.title)")
                .accessibilityHint("Tap to change whether you reached this feature")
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
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .accessibilityLabel("Tested")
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
