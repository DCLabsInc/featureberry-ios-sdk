#if canImport(UIKit) && canImport(ReplayKit)
import Combine
import AVFoundation
import Photos
import ReplayKit
import SwiftUI
import UIKit
import UserNotifications

enum RecordingStartFailureMessage {
    static func message(for error: Error) -> String {
        let recorderError = error as NSError
        if recorderError.domain == RPRecordingErrorDomain,
           recorderError.code == RPRecordingErrorCode.userDeclined.rawValue {
            return "You chose not to record the session. You can still submit feedback but may miss out on any associated rewards"
        }

        return "\(error.localizedDescription)\n\n(\(String(reflecting: error)))\n\nYou can still submit your feedback without a video."
    }
}

/// Entry point of the SDK.
@MainActor
public final class FeatureBerrySessionManager: ObservableObject {
    public static let shared = FeatureBerrySessionManager()

    /// Shows a pink dot under each touch in the recorded video.
    public var showsTouchIndicator = true
    /// How long a quick tap is held back so the dot reaches the video before the app reacts, in seconds. 0 disables.
    public var tapDelay: TimeInterval = 0.2

    private struct Configuration {
        let client: FeatureBerryClient
        let testType: FeatureBerryTestType
        let codeword: String
        let checklistItems: [String]
    }

    private var configuration: Configuration?
    private var currentTest: FeatureBerryTest?
    @Published private var checkedItems = Set<String>()
    private let recorder = ScreenRecorder()
    private let privacyMaskOverlay = PrivacyMaskOverlay()
    private var privacyMaskViews: [WeakPrivacyMaskView] = []
    private var overlay: FloatingOverlay?
    private var menuController: UIViewController?
    private var pendingVideoURL: URL?
    private var awaitingFeedback = false
    private var backgroundObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?
    private var isActive = false
    private var isCancelling = false
    private var stoppingRecording: Task<URL?, Never>?
    private var limitTask: Task<Void, Never>?
    private var crashRecovery: CrashRecovery?
    private var launchObserver: NSObjectProtocol?
    @Published private(set) var boardContext: BoardRecordingContext?
    @Published private(set) var boardVideoDuration: String?
    @Published private(set) var boardAwaitingFeedback = false
    private var boardNeedsPresentation = false
    private var boardClient: FeatureBerryClient?
    private var boardSubmitting = false
    public init() {}

    // MARK: Configuration

    public func configure(
        apiKey: String,
        testType: FeatureBerryTestType,
        codeword: String,
        checklistItems: [String]
    ) {
        configuration = Configuration(
            client: FeatureBerryClient(configuration: FeatureBerryConfiguration(apiKey: apiKey)),
            testType: testType,
            codeword: codeword,
            checklistItems: checklistItems)
        recoverFromCrashIfNeeded()
    }

    func isConfiguredForRelease(codeword: String) -> Bool {
        configuration?.testType == .release && configuration?.codeword == codeword
    }

    func addPrivacyMaskView(_ view: UIView) {
        privacyMaskViews.removeAll { $0.view == nil }
        guard !privacyMaskViews.contains(where: { $0.view === view }) else { return }
        privacyMaskViews.append(WeakPrivacyMaskView(view))
        privacyMaskOverlay.setViews(privacyMaskViews.compactMap(\.view))
    }

    func removePrivacyMaskView(_ view: UIView) {
        privacyMaskViews.removeAll { $0.view == nil || $0.view === view }
        privacyMaskOverlay.setViews(privacyMaskViews.compactMap(\.view))
    }

    var registeredPrivacyMaskViews: [UIView] { privacyMaskViews.compactMap(\.view) }

    // MARK: Crash recovery

    private func recoverFromCrashIfNeeded() {
        guard CrashReporter.boardContext == nil else { return }
        guard crashRecovery == nil, !isActive, let recovery = CrashReporter.recoverCrashedSession() else { return }
        if let video = recovery.videoURL, !recovery.savedToPhotos {
            Task { @MainActor in
                if await self.saveToCameraRoll(video) {
                    CrashReporter.markSavedToPhotos()
                    self.crashRecovery?.savedToPhotos = true
                }
            }
        }
        crashRecovery = recovery
        presentCrashFeedbackWhenReady()
    }

    private func presentCrashFeedbackWhenReady() {
        if let scene = Self.activeScene() {
            // Let the host app finish its own launch UI first.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                await self.beginCrashFeedback(in: Self.activeScene() ?? scene)
            }
            return
        }
        launchObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, let observer = self.launchObserver else { return }
                NotificationCenter.default.removeObserver(observer)
                self.launchObserver = nil
                self.presentCrashFeedbackWhenReady()
            }
        }
    }

    private static func activeScene() -> UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })
    }

    private static let readinessRetryLimit = 10
    private static let readinessRetryDelay: Duration = .milliseconds(250)

    /// Waits briefly for a foreground-active scene and a presenter attached to a window.
    /// Returns nil if they are still not ready after a bounded number of retries.
    private static func readyPresenter(for viewController: UIViewController) async -> UIViewController? {
        for attempt in 0...readinessRetryLimit {
            if let window = viewController.viewIfLoaded?.window,
               window.windowScene?.activationState == .foregroundActive {
                return viewController
            }
            if attempt < readinessRetryLimit { try? await Task.sleep(for: readinessRetryDelay) }
        }
        return nil
    }

    /// Waits briefly for a foreground-active scene; returns nil after a bounded number of retries.
    private static func readyScene(preferred: UIWindowScene?) async -> UIWindowScene? {
        for attempt in 0...readinessRetryLimit {
            if let preferred, preferred.activationState == .foregroundActive { return preferred }
            if let scene = activeScene() { return scene }
            if attempt < readinessRetryLimit { try? await Task.sleep(for: readinessRetryDelay) }
        }
        return nil
    }

    private func beginCrashFeedback(in scene: UIWindowScene) async {
        guard let configuration, let recovery = crashRecovery, !isActive else { return }
        let definition = try? await configuration.client.fetchTestDefinition(
            testType: configuration.testType, codeword: configuration.codeword)
        guard !isActive else { return }
        checkedItems.removeAll()
        currentTest = FeatureBerryTest(
            title: "Test session",
            instructions: "The app crashed. Your recording and crash log will be sent when you submit.",
            checklist: configuration.checklistItems.map {
                FeatureBerryTest.ChecklistItem(key: $0, label: $0, kind: "task")
            },
            showPassFailButtons: definition?.showPassFailButtons ?? false,
            reward: definition?.reward)
        isActive = true
        awaitingFeedback = true
        pendingVideoURL = recovery.videoURL
        let overlay = FloatingOverlay { [weak self] in self?.presentMenu() }
        overlay.show(in: scene)
        self.overlay = overlay
        presentMenu(initialFeedback: "Crashed - logs attached")
    }

    /// Automatically ticks a configured checklist item during an active session.
    /// The index is zero-based and refers to the order of `checklistItems` passed to `configure`.
    public func tickChecklistItem(at index: Int) {
        guard isActive,
              let configuration,
              configuration.checklistItems.indices.contains(index)
        else { return }
        checkedItems.insert(configuration.checklistItems[index])
    }

    var checkedChecklistItemKeys: Set<String> { checkedItems }

    func toggleChecklistItem(key: String) {
        if checkedItems.contains(key) {
            checkedItems.remove(key)
        } else {
            checkedItems.insert(key)
        }
    }

    // MARK: Session start

    func recoverBoardSession(appShortName: String, apiKey: String, baseURL: URL) async {
        guard !isActive, let context = CrashReporter.boardContext,
              context.appShortName == appShortName, context.baseURL == baseURL,
              let recovery = CrashReporter.recoverBoardSession() else { return }
        boardContext = context
        boardClient = FeatureBerryClient(configuration: .init(apiKey: apiKey, baseURL: baseURL))
        crashRecovery = recovery
        pendingVideoURL = recovery.videoURL
        awaitingFeedback = true
        boardAwaitingFeedback = true
        isActive = true
        await updateBoardVideoDuration()
    }

    func startBoardRecording(
        context: BoardRecordingContext, apiKey: String
    ) async throws {
        guard !isActive, CrashReporter.boardContext == nil else {
            throw BoardRecordingError.sessionInProgress
        }
        guard let scene = await Self.readyScene(preferred: nil), !isActive else {
            throw BoardRecordingError.sceneUnavailable
        }
        isActive = true
        do {
            privacyMaskOverlay.show(in: scene, masking: registeredPrivacyMaskViews)
            try await recorder.start()
        } catch {
            privacyMaskOverlay.stop()
            isActive = false
            throw error
        }
        boardContext = context
        boardClient = FeatureBerryClient(configuration: .init(apiKey: apiKey, baseURL: context.baseURL))
        awaitingFeedback = false
        boardAwaitingFeedback = false
        boardNeedsPresentation = false
        boardVideoDuration = nil
        pendingVideoURL = nil
        CrashReporter.beginSession(videoFileName: recorder.currentVideoFileName, board: context)
        recorder.onStreamError = { [weak self] _ in
            Task { @MainActor in await self?.stopBoardRecording() }
        }
        showBoardOverlay(in: scene)
        if showsTouchIndicator, let host = overlay?.presenter?.view {
            TouchIndicator.shared.start(in: host, ignoring: overlay?.overlayWindow, minimumVisibleTime: tapDelay)
        }
        observeLifecycle()
        scheduleRecordingLimit()
    }

    private func showBoardOverlay(in scene: UIWindowScene) {
        let overlay = FloatingOverlay(showsStop: true) { [weak self] in
            Task { @MainActor in await self?.stopBoardRecording() }
        }
        overlay.show(in: scene)
        self.overlay = overlay
    }

    private func stopBoardRecording() async {
        guard isActive, boardContext != nil, !boardSubmitting, !awaitingFeedback else { return }
        boardSubmitting = true
        limitTask?.cancel()
        awaitingFeedback = true
        TouchIndicator.shared.stop()
        let scene = overlay?.presenter?.view.window?.windowScene
        pendingVideoURL = await stopRecording()
        await updateBoardVideoDuration()
        boardAwaitingFeedback = true
        boardNeedsPresentation = true
        overlay?.hide()
        overlay = nil
        boardSubmitting = false
        await presentBoardFeedback(in: scene)
    }

    private func updateBoardVideoDuration() async {
        guard let video = pendingVideoURL else {
            boardVideoDuration = nil
            return
        }
        let duration = (try? await AVURLAsset(url: video).load(.duration))?.seconds ?? 0
        boardVideoDuration = RecordingLimits.formattedDuration(duration)
    }

    private func presentBoardFeedback(in scene: UIWindowScene?) async {
        guard let scene, scene.activationState == .foregroundActive else { return }
        for attempt in 0...Self.readinessRetryLimit {
            guard boardNeedsPresentation, let context = boardContext, let client = boardClient else { return }
            if FeatureBerryFeatureBoard.presentRecordingFeedback(
                in: scene, context: context, apiKey: client.configuration.apiKey) {
                boardNeedsPresentation = false
                return
            }
            if attempt < Self.readinessRetryLimit { try? await Task.sleep(for: Self.readinessRetryDelay) }
        }
    }

    func submitBoardRecording(feedback: String) async throws {
        guard isActive, awaitingFeedback, !boardSubmitting, var context = boardContext, let client = boardClient else {
            throw BoardRecordingError.sessionInProgress
        }
        boardSubmitting = true
        defer { boardSubmitting = false }
        if context.testRecordId == nil {
            context.feedback = feedback
            boardContext = context
            CrashReporter.updateBoardContext(context)
        }
        let size = pendingVideoURL.map(RecordingLimits.fileSize(at:)) ?? 0
        let tooLarge = RecordingLimits.exceedsUploadLimit(fileSize: size)
        if context.testRecordId == nil {
            let identity = try FeatureBerryIdentity.current(appShortName: context.appShortName)
            let telemetry = await FeatureBerryDeviceTelemetry.collect()
            let data = try await client.send(request: client.makeResultRequest(
                context.result(identity: identity),
                telemetry: telemetry,
                appShortName: FeatureBerry.client?.appShortName))
            context.testRecordId = try JSONDecoder().decode(FeatureBerryClient.TestResultResponse.self, from: data).testRecordId
            boardContext = context
            CrashReporter.updateBoardContext(context)
        }
        guard let recordId = context.testRecordId else { return }
        if let video = pendingVideoURL, !tooLarge {
            let endpoint = try client.makeVideoRequestURL(testRecordId: recordId)
            try await SessionUploader(apiKey: client.configuration.apiKey, endpoint: endpoint).upload(videoURL: video)
        }
        if let crashLog = crashRecovery?.crashLogURL,
           let endpoint = try? client.makeRequest(method: "POST", path: "/tests/\(recordId)/crash-log").url {
            try? await SessionUploader(apiKey: client.configuration.apiKey, endpoint: endpoint)
                .upload(fileURL: crashLog, field: "crashLog", mimeType: "text/plain")
        }
        var saved = crashRecovery?.savedToPhotos ?? false
        if !saved, let video = pendingVideoURL { saved = await saveToCameraRoll(video) }
        let scene = Self.activeScene()
        await finishSession()
        if tooLarge { presentOversizeAlert(in: scene, savedToPhotos: saved, bytes: size) }
    }

    @discardableResult
    func submitBugRecording(title: String, description: String?) async throws -> Int {
        guard isActive, awaitingFeedback, !boardSubmitting,
              var context = boardContext, context.isBugReport,
              let client = boardClient else {
            throw BoardRecordingError.sessionInProgress
        }
        boardSubmitting = true
        defer { boardSubmitting = false }
        let identity = try FeatureBerryIdentity.current(appShortName: context.appShortName)
        let configuration = FeatureBoardConfiguration(
            appShortName: context.appShortName, apiKey: client.configuration.apiKey, baseURL: context.baseURL)
        let bugID: Int
        if let existingID = context.bugRecordId {
            bugID = existingID
        } else {
            guard let createdID = try await FeatureBoardDiscussionClient(configuration: configuration)
                .submitBug(title: title, description: description, identity: identity) else {
                throw FeatureBoardDiscussionError.missingBugID
            }
            bugID = createdID
            context.bugRecordId = bugID
            boardContext = context
            CrashReporter.updateBoardContext(context)
        }
        let size = pendingVideoURL.map(RecordingLimits.fileSize(at:)) ?? 0
        let tooLarge = RecordingLimits.exceedsUploadLimit(fileSize: size)
        if let video = pendingVideoURL, !tooLarge {
            try await FeatureBoardDiscussionClient(configuration: configuration)
                .uploadBugVideo(bugID: bugID, videoURL: video, identity: identity)
        }
        var saved = crashRecovery?.savedToPhotos ?? false
        if !saved, let video = pendingVideoURL { saved = await saveToCameraRoll(video) }
        let scene = Self.activeScene()
        await finishSession()
        if tooLarge { presentOversizeAlert(in: scene, savedToPhotos: saved, bytes: size) }
        return bugID
    }

    @MainActor
    public func startSession(presentingFrom viewController: UIViewController) {
        #if DEBUG
        dispatchPrecondition(condition: .onQueue(.main))
        #endif
        guard let configuration, !isActive, CrashReporter.boardContext == nil else { return }
        checkedItems.removeAll()
        Task { @MainActor in
            // If the definition can't be fetched, fall back to the feedback-only flow.
            let definition = try? await configuration.client.fetchTestDefinition(
                testType: configuration.testType, codeword: configuration.codeword)
            guard !self.isActive else { return }
            self.currentTest = FeatureBerryTest(
                title: "Test session",
                instructions: "Tick each item as you complete it, then submit your result.",
                checklist: configuration.checklistItems.map {
                    FeatureBerryTest.ChecklistItem(key: $0, label: $0, kind: "task")
                },
                showPassFailButtons: definition?.showPassFailButtons ?? false,
                reward: definition?.reward)
            // SwiftUI hosts may call this from onAppear before the scene/presenter is ready.
            guard let presenter = await Self.readyPresenter(for: viewController), !self.isActive else {
                self.currentTest = nil
                return
            }
            self.presentConfirmation(from: presenter)
        }
    }

    private func presentConfirmation(from viewController: UIViewController) {
        let reward = currentTest?.reward
        let host = UIHostingController(rootView: SessionConfirmationView(reward: reward) { [weak self, weak viewController] record in
            guard let self, let viewController else { return }
            Task { @MainActor in await self.beginRecording(from: viewController, record: record) }
        })
        host.modalPresentationStyle = .overFullScreen
        host.view.backgroundColor = .clear
        viewController.present(host, animated: true)
    }

    private func beginRecording(from viewController: UIViewController, record: Bool) async {
        var recording = record
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        if record {
            let hint = RecordingHintOverlay()
            if let scene = viewController.viewIfLoaded?.window?.windowScene ?? Self.activeScene() {
                hint.show(in: scene, hasReward: currentTest?.reward != nil)
            }
            defer { hint.hide() }
            do {
                let maskViews = registeredPrivacyMaskViews
                guard let scene = viewController.viewIfLoaded?.window?.windowScene ?? Self.activeScene() else {
                    throw PrivacyMaskError.sceneUnavailable
                }
                privacyMaskOverlay.show(in: scene, masking: maskViews)
                try await recorder.start()
            } catch {
                privacyMaskOverlay.stop()
                // The session continues without video so testers can still submit feedback.
                recording = false
                let alert = UIAlertController(
                    title: "Couldn't start recording",
                    message: RecordingStartFailureMessage.message(for: error),
                    preferredStyle: .alert)
                Self.stylePopup(alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                Self.topMost(from: viewController).present(alert, animated: true)
            }
        }
        isActive = true
        awaitingFeedback = false
        pendingVideoURL = nil
        CrashReporter.beginSession(videoFileName: recording ? recorder.currentVideoFileName : nil)
        recorder.onStreamError = { [weak self] _ in
            Task { @MainActor in await self?.handleInterruption() }
        }
        if let scene = await Self.readyScene(preferred: viewController.viewIfLoaded?.window?.windowScene) {
            let overlay = FloatingOverlay { [weak self] in self?.presentMenu() }
            overlay.show(in: scene)
            self.overlay = overlay
            if recording, showsTouchIndicator, let host = overlay.presenter?.view {
                TouchIndicator.shared.start(in: host, ignoring: overlay.overlayWindow, minimumVisibleTime: tapDelay)
            }
        }
        observeLifecycle()
        if recording { scheduleRecordingLimit() }
    }

    private func scheduleRecordingLimit() {
        limitTask?.cancel()
        limitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(RecordingLimits.maxDuration))
            guard !Task.isCancelled else { return }
            await self?.handleRecordingLimitReached()
        }
    }

    private func handleRecordingLimitReached() async {
        if boardContext != nil {
            limitTask = nil
            await stopBoardRecording()
            return
        }
        guard isActive, !isCancelling, !awaitingFeedback else { return }
        awaitingFeedback = true
        TouchIndicator.shared.stop()
        let videoURL = await stopRecording()
        guard isActive, !isCancelling else { return }
        pendingVideoURL = videoURL

        let minutes = Int((RecordingLimits.maxDuration / 60).rounded(.down))
        let alert = UIAlertController(
            title: "Recording stopped",
            message: "Recording stopped automatically after about \(minutes) minutes to keep the video under 100 MB. Please submit your feedback now.",
            preferredStyle: .alert)
        Self.stylePopup(alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in
            Task { @MainActor in self?.presentMenu() }
        })
        if let presenter = overlay?.presenter {
            Self.topMost(from: presenter).present(alert, animated: true)
        }
    }

    private static func topMost(from controller: UIViewController) -> UIViewController {
        var top = controller
        while let presented = top.presentedViewController { top = presented }
        return top
    }

    private func presentOversizeAlert(in scene: UIWindowScene?, savedToPhotos: Bool, bytes: Int64) {
        guard let window = scene?.windows.first(where: { !($0 is PassthroughWindow) && $0.isKeyWindow })
            ?? scene?.windows.first(where: { !($0 is PassthroughWindow) }),
              let root = window.rootViewController
        else { return }
        let megabytes = Int((Double(bytes) / 1_000_000).rounded())
        let location = savedToPhotos
            ? "It has been saved to your Photos library. Please upload it manually from there."
            : "It could not be saved to your Photos library."
        let alert = UIAlertController(
            title: "Video too large to upload",
            message: "Your recording is \(megabytes) MB, which is over the 100 MB upload limit, so it was not uploaded. Your feedback was submitted. \(location)",
            preferredStyle: .alert)
        Self.stylePopup(alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        Self.topMost(from: root).present(alert, animated: true)
    }

    private static func stylePopup(_ alert: UIAlertController) {
        alert.overrideUserInterfaceStyle = .dark
        alert.view.tintColor = .systemPink
    }

    // MARK: Menu

    private func presentMenu(initialFeedback: String = "") {
        // A swipe-dismissed sheet leaves a stale reference behind.
        if let menu = menuController, menu.presentingViewController == nil {
            menuController = nil
            overlay?.restoreKey()
        }
        guard !isCancelling, menuController == nil, let presenter = overlay?.presenter else { return }
        guard let test = currentTest else { return }
        let view = ChecklistMenuView(test: test, sessionManager: self, initialFeedback: initialFeedback) { [weak self] outcome, feedback, checkedItems in
            guard let self, let configuration = self.configuration else { return }
            guard let identity = try await FeatureBerryIdentity.acceptedIdentity(
                appShortName: FeatureBerry.client?.appShortName) else {
                throw FeatureBerryIdentityError.nameDeclined
            }
            let result = FeatureBerryTestResult(
                testType: configuration.testType,
                codeword: configuration.codeword,
                vendorId: identity.vendorId,
                testerName: identity.testerName,
                outcome: outcome,
                feedback: feedback,
                checkedItems: checkedItems,
                appShortName: FeatureBerry.client?.appShortName)
            try await self.submit(result)
        }
        let host = UIHostingController(rootView: view)
        host.modalPresentationStyle = .pageSheet
        menuController = host
        overlay?.makeKey()
        presenter.present(host, animated: true)
    }

    private func dismissMenu() async {
        guard let menu = menuController else { return }
        menuController = nil
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            menu.dismiss(animated: true) { continuation.resume() }
        }
        overlay?.restoreKey()
    }

    func cancelSession() async {
        guard isActive, !isCancelling else { return }
        isCancelling = true
        limitTask?.cancel()
        stopObserving()
        await dismissMenu()
        await finishSession()
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["com.featureberry.sdk.paused"])
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["com.featureberry.sdk.paused"])
        isCancelling = false
    }

    // MARK: Lifecycle

    private func observeLifecycle() {
        let center = NotificationCenter.default
        backgroundObserver = center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.handleInterruption() }
        }
        foregroundObserver = center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleForeground() }
        }
    }

    private func stopObserving() {
        [backgroundObserver, foregroundObserver].compactMap { $0 }.forEach(NotificationCenter.default.removeObserver)
        backgroundObserver = nil
        foregroundObserver = nil
    }

    private func handleInterruption() async {
        guard isActive, !isCancelling else { return }
        if boardContext != nil {
            guard !awaitingFeedback, !boardSubmitting else { return }
            let taskID = UIApplication.shared.beginBackgroundTask(withName: "FeatureBerry.finalize")
            await stopBoardRecording()
            if taskID != .invalid { UIApplication.shared.endBackgroundTask(taskID) }
            return
        }
        if !awaitingFeedback {
            awaitingFeedback = true
            TouchIndicator.shared.stop()
            let taskID = UIApplication.shared.beginBackgroundTask(withName: "FeatureBerry.finalize")
            let videoURL = await stopRecording()
            if taskID != .invalid { UIApplication.shared.endBackgroundTask(taskID) }
            guard isActive, !isCancelling else { return }
            pendingVideoURL = videoURL
        }

        let content = UNMutableNotificationContent()
        content.title = "Feedback needed"
        content.body = "Tap here to return to the app and submit your test feedback."
        content.sound = .default
        let request = UNNotificationRequest(identifier: "com.featureberry.sdk.paused", content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
        if !isActive || isCancelling {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [request.identifier])
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [request.identifier])
        }
    }

    private func handleForeground() {
        guard isActive, !isCancelling, awaitingFeedback else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["com.featureberry.sdk.paused"])
        if boardContext != nil {
            Task { @MainActor in await presentBoardFeedback(in: Self.activeScene()) }
            return
        }
        presentMenu()
    }

    // MARK: Completion

    private func submit(_ result: FeatureBerryTestResult) async throws {
        guard isActive, let configuration else { return }
        if !awaitingFeedback && pendingVideoURL == nil {
            pendingVideoURL = await stopRecording()
        }
        let videoSize = pendingVideoURL.map(RecordingLimits.fileSize(at:)) ?? 0
        let tooLarge = RecordingLimits.exceedsUploadLimit(fileSize: videoSize)
        let recovery = crashRecovery
        let telemetry = await FeatureBerryDeviceTelemetry.collect()
        try await configuration.client.submitTestResult(
            result,
            telemetry: telemetry,
            videoURL: tooLarge ? nil : pendingVideoURL,
            crashLogURL: recovery?.crashLogURL)
        var savedToPhotos = recovery?.savedToPhotos ?? false
        if recovery == nil, let videoURL = pendingVideoURL { savedToPhotos = await saveToCameraRoll(videoURL) }
        let scene = overlay?.presenter?.view.window?.windowScene
        await dismissMenu()
        await finishSession()
        if tooLarge { presentOversizeAlert(in: scene, savedToPhotos: savedToPhotos, bytes: videoSize) }
    }

    @discardableResult
    private func saveToCameraRoll(_ url: URL) async -> Bool {
        await Self.saveVideoToPhotoLibrary(url)
    }

    // Nonisolated so Photos' callbacks, which run on its own queues, are not main-actor isolated.
    private nonisolated static func saveVideoToPhotoLibrary(_ url: URL) async -> Bool {
        // Requesting access without this Info.plist key terminates the app.
        guard Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") != nil else { return false }
        let status = await withCheckedContinuation { (continuation: CheckedContinuation<PHAuthorizationStatus, Never>) in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { continuation.resume(returning: $0) }
        }
        guard status == .authorized else { return false }

        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            PHPhotoLibrary.shared().performChanges({
                _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }, completionHandler: { success, _ in
                continuation.resume(returning: success)
            })
        }
    }

    private func finishSession() async {
        guard isActive else { return }
        limitTask?.cancel()
        limitTask = nil
        stopObserving()
        TouchIndicator.shared.stop()
        overlay?.hide()
        overlay = nil
        var videoURL = pendingVideoURL
        if videoURL == nil {
            videoURL = await stopRecording()
        }
        privacyMaskOverlay.stop()
        pendingVideoURL = nil
        awaitingFeedback = false
        checkedItems.removeAll()
        if let videoURL { try? FileManager.default.removeItem(at: videoURL) }
        crashRecovery = nil
        CrashReporter.endSession()
        currentTest = nil
        boardContext = nil
        boardClient = nil
        boardVideoDuration = nil
        boardAwaitingFeedback = false
        boardNeedsPresentation = false
        isActive = false
    }

    private enum BoardRecordingError: LocalizedError {
        case sessionInProgress
        case sceneUnavailable

        var errorDescription: String? {
            switch self {
            case .sessionInProgress: "Another test session or a pending recording is already active."
            case .sceneUnavailable: "The app is not ready to record."
            }
        }
    }

    private func stopRecording() async -> URL? {
        if let stoppingRecording { return await stoppingRecording.value }
        let task = Task { @MainActor in
            let videoURL = await recorder.stop()
            privacyMaskOverlay.stop()
            stoppingRecording = nil
            return videoURL
        }
        stoppingRecording = task
        return await task.value
    }
}

@MainActor
private final class WeakPrivacyMaskView {
    weak var view: UIView?

    init(_ view: UIView) {
        self.view = view
    }
}
#endif
