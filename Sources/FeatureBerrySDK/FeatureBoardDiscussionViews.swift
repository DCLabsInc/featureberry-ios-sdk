#if canImport(SwiftUI) && canImport(UIKit) && canImport(AuthenticationServices) && canImport(ReplayKit)
import SwiftUI

@MainActor
struct FeatureBoardBugReportsView: View {
    let configuration: FeatureBoardConfiguration
    @Environment(\.dismiss) private var dismiss
    @State private var authentication: FeatureBoardAuthentication
    @State private var bugs: [FeatureBoardBug] = []
    @State private var path: [Int] = []
    @State private var isLoading = false
    @State private var showingSignIn = false
    @State private var showingNewBug = false
    @State private var message: String?
    @State private var requestGeneration = 0

    init(configuration: FeatureBoardConfiguration) {
        self.configuration = configuration
        _authentication = State(initialValue: FeatureBoardAuthentication(configuration: configuration))
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if authentication.validSession == nil {
                    ContentUnavailableView {
                        Label("Sign in to see your bug reports", systemImage: "person.crop.circle")
                    } description: {
                        if let error = authentication.errorMessage ?? message { Text(error) }
                    } actions: {
                        Button("Sign in with Apple") { showingSignIn = true }
                    }
                } else if isLoading && bugs.isEmpty {
                    ProgressView("Loading bug reports")
                } else if bugs.isEmpty {
                    ContentUnavailableView {
                        Label("No bug reports", systemImage: "ladybug")
                    } description: {
                        Text(message ?? "Your bug reports will appear here.")
                    } actions: {
                        if message != nil { Button("Retry") { Task { await loadBugs() } } }
                    }
                } else {
                    List(bugs) { bug in
                        Button {
                            path.append(bug.id)
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(bug.feature.title).foregroundStyle(.primary)
                                    if let status = bug.feature.horizon ?? bug.feature.status {
                                        Text(status).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if bug.unreadAdminCommentCount > 0 {
                                    Text("\(bug.unreadAdminCommentCount)")
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(.red, in: Capsule())
                                        .accessibilityLabel("\(bug.unreadAdminCommentCount) unread admin comments")
                                }
                                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .refreshable { await loadBugs() }
                    .overlay(alignment: .top) {
                        if let message {
                            Text(message).font(.footnote).foregroundStyle(.red)
                                .padding(8).background(.regularMaterial)
                        }
                    }
                }
            }
            .navigationTitle("Bug reports")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if authentication.validSession != nil {
                    Button("New Bug") { showingNewBug = true }
                        .buttonStyle(.borderedProminent)
                        .tint(.pink)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(.bar)
                }
            }
            .navigationDestination(for: Int.self) { id in
                if let bug = bugs.first(where: { $0.id == id }) {
                    FeatureBoardDetail(
                        feature: bug.feature, appShortName: configuration.appShortName,
                        apiKey: configuration.apiKey, baseURL: configuration.baseURL,
                        email: authentication.validSession?.email ?? "", testerName: "", hasReached: false,
                        onRecordingStarted: {}, onTested: { _, _ in }, authentication: authentication)
                }
            }
        }
        .task { await loadBugs() }
        .onChange(of: path) { _, value in
            if value.isEmpty { Task { await loadBugs() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if path.isEmpty { Task { await loadBugs() } }
        }
        .sheet(isPresented: $showingSignIn) {
            FeatureBoardAuthenticatedSignIn(authentication: authentication) {
                bugs = []
                Task { await loadBugs() }
            }
            .presentationDetents([.medium])
        }
        .sheet(isPresented: $showingNewBug) {
            FeatureBoardNewBugView(configuration: configuration, authentication: authentication) {
                showingNewBug = false
                Task { await loadBugs() }
            }
        }
    }

    private func loadBugs() async {
        requestGeneration += 1
        let generation = requestGeneration
        guard let session = authentication.validSession else {
            bugs = []
            isLoading = false
            return
        }
        isLoading = true
        defer { if generation == requestGeneration { isLoading = false } }
        do {
            let values = try await FeatureBoardDiscussionClient(configuration: configuration)
                .fetchBugs(token: session.accessToken)
            guard !Task.isCancelled, generation == requestGeneration,
                  authentication.validSession?.accessToken == session.accessToken else { return }
            bugs = values
            message = nil
        } catch {
            guard !Task.isCancelled, generation == requestGeneration,
                  authentication.validSession?.accessToken == session.accessToken else { return }
            message = authentication.handle(error)
            if authentication.validSession == nil { bugs = [] }
        }
    }
}

@MainActor
private struct FeatureBoardNewBugView: View {
    let configuration: FeatureBoardConfiguration
    let authentication: FeatureBoardAuthentication
    let onSubmitted: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var description = ""
    @State private var isSubmitting = false
    @State private var showingSignIn = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Bug title", text: $title)
                    .textInputAutocapitalization(.sentences)
                TextField("Description (optional)", text: $description, axis: .vertical)
                    .lineLimit(3...6)
                if let message { Text(message).foregroundStyle(.red) }
                if authentication.validSession == nil {
                    Button("Sign in with Apple") { showingSignIn = true }
                }
            }
            .navigationTitle("New Bug")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Submit") { Task { await submit() } }
                        .disabled(isSubmitting || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .sheet(isPresented: $showingSignIn) {
            FeatureBoardAuthenticatedSignIn(authentication: authentication) { message = nil }
                .presentationDetents([.medium])
        }
    }

    private func submit() async {
        guard let session = authentication.validSession else {
            showingSignIn = true
            return
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !isSubmitting else { return }
        let trimmedDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await FeatureBoardDiscussionClient(configuration: configuration).submitBug(
                title: trimmedTitle, description: trimmedDescription.isEmpty ? nil : trimmedDescription,
                email: session.email, token: session.accessToken)
            onSubmitted()
        } catch {
            guard !Task.isCancelled else { return }
            message = authentication.handle(error)
        }
    }
}

@MainActor
struct FeatureBoardCommentsSection: View {
    let featureID: Int
    let isBug: Bool
    let configuration: FeatureBoardConfiguration
    @State private var authentication: FeatureBoardAuthentication
    @State private var comments: [FeatureBoardComment] = []
    @State private var comment = ""
    @State private var isLoading = false
    @State private var isSubmitting = false
    @State private var showingSignIn = false
    @State private var message: String?
    @State private var requestGeneration = 0

    init(
        featureID: Int, isBug: Bool, configuration: FeatureBoardConfiguration,
        authentication: FeatureBoardAuthentication? = nil
    ) {
        self.featureID = featureID
        self.isBug = isBug
        self.configuration = configuration
        _authentication = State(initialValue: authentication ?? FeatureBoardAuthentication(configuration: configuration))
    }

    var body: some View {
        Section("Comments") {
            if isLoading {
                ProgressView("Loading comments")
            } else if comments.isEmpty && message == nil {
                Text("No comments yet.").foregroundStyle(.secondary)
            }
            ForEach(comments) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(item.authorDisplayName).font(.subheadline.bold())
                        if item.isAdmin {
                            Text("Admin").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(item.createdAt).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(item.body)
                }
            }
            if let error = message ?? authentication.errorMessage {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
            if isBug && authentication.validSession == nil {
                Button("Sign in to view comments") { showingSignIn = true }
            }
            Button("Refresh comments") { Task { await loadComments() } }
                .disabled(isLoading)
            TextField("Write a comment", text: $comment, axis: .vertical)
                .lineLimit(2...5)
            Button("Add comment") {
                if authentication.validSession == nil {
                    showingSignIn = true
                } else {
                    Task { await submitComment() }
                }
            }
            .disabled(isLoading || isSubmitting || comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .task { await loadComments() }
        .sheet(isPresented: $showingSignIn) {
            FeatureBoardAuthenticatedSignIn(authentication: authentication) {
                if isBug { comments = [] }
                Task { await loadComments() }
            }
            .presentationDetents([.medium])
        }
    }

    private func loadComments() async {
        requestGeneration += 1
        let generation = requestGeneration
        let session = authentication.validSession
        if isBug && session == nil {
            comments = []
            isLoading = false
            message = "Sign in to view this bug's comments."
            return
        }
        isLoading = true
        defer { if generation == requestGeneration { isLoading = false } }
        do {
            let client = FeatureBoardDiscussionClient(configuration: configuration)
            let values = try await client.fetchComments(
                featureID: featureID, token: isBug ? session?.accessToken : nil)
            guard !Task.isCancelled, generation == requestGeneration,
                  !isBug || authentication.validSession?.accessToken == session?.accessToken else { return }
            comments = values
            if isBug, let session, let lastAdminComment = values.last(where: \.isAdmin) {
                try await client.markRead(
                    featureID: featureID, lastAdminCommentID: lastAdminComment.id, token: session.accessToken)
            }
            guard !Task.isCancelled, generation == requestGeneration,
                  !isBug || authentication.validSession?.accessToken == session?.accessToken else { return }
            message = nil
        } catch {
            guard !Task.isCancelled, generation == requestGeneration,
                  !isBug || authentication.validSession?.accessToken == session?.accessToken else { return }
            message = isBug ? authentication.handle(error) : error.localizedDescription
            if isBug && authentication.validSession == nil { comments = [] }
        }
    }

    private func submitComment() async {
        guard let session = authentication.validSession, !isSubmitting else {
            showingSignIn = true
            return
        }
        let body = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await FeatureBoardDiscussionClient(configuration: configuration)
                .submitComment(featureID: featureID, body: body, token: session.accessToken)
            comment = ""
            await loadComments()
        } catch {
            guard !Task.isCancelled else { return }
            message = authentication.handle(error)
            if isBug && authentication.validSession == nil { comments = [] }
        }
    }
}
#endif
