#if canImport(SwiftUI) && canImport(UIKit) && canImport(ReplayKit)
import SwiftUI
import UIKit

@MainActor
struct FeatureBoardBugReportsView: View {
    let configuration: FeatureBoardConfiguration
    @Environment(\.dismiss) private var dismiss
    @State private var bugs: [FeatureBoardBug] = []
    @State private var path: [Int] = []
    @State private var isLoading = false
    @State private var showingNewBug = false
    @State private var message: String?
    @State private var requestGeneration = 0

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if isLoading && bugs.isEmpty {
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
                            HStack(spacing: 14) {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(bug.feature.title)
                                            .font(.headline)
                                            .lineLimit(2)
                                            .foregroundStyle(.primary)
                                        Spacer(minLength: 0)
                                        if let status = bug.feature.horizon ?? bug.feature.status {
                                            Text(status)
                                                .font(.caption.weight(.semibold))
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 5)
                                                .background(statusBackground(status), in: Capsule())
                                                .foregroundStyle(statusForeground(status))
                                        }
                                    }
                                    if let description = bug.feature.description, !description.isEmpty {
                                        Text(description)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                if bug.unreadAdminCommentCount > 0 {
                                    Text("\(bug.unreadAdminCommentCount)")
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(.red, in: Capsule())
                                        .accessibilityLabel("\(bug.unreadAdminCommentCount) unread admin comments")
                                }
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowSeparator(.visible)
                    }
                    .listStyle(.plain)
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
                ToolbarItem(placement: .topBarTrailing) { Button("Close") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                Button("New Bug") { Task { await startNewBug() } }
                    .buttonStyle(.borderedProminent)
                    .tint(.pink)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(.bar)
            }
            .navigationDestination(for: Int.self) { id in
                if let bug = bugs.first(where: { $0.id == id }) {
                    FeatureBoardDetail(
                        feature: bug.feature, appShortName: configuration.appShortName,
                        apiKey: configuration.apiKey, baseURL: configuration.baseURL,
                        hasReached: false, onRecordingStarted: {}, onTested: { _, _ in })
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
        .sheet(isPresented: $showingNewBug) {
            FeatureBoardNewBugView(configuration: configuration) {
                showingNewBug = false
                Task { await loadBugs() }
            }
        }
    }

    /// Makes sure the user has accepted a tester name before the bug form opens.
    private func startNewBug() async {
        do {
            guard try await FeatureBerryIdentity.acceptedIdentity(
                appShortName: configuration.appShortName) != nil else { return }
            showingNewBug = true
        } catch {
            message = error.localizedDescription
        }
    }

    private func fetchOwnBugs(identity: FeatureBerryUserIdentity) async -> Result<[FeatureBoardBug], Error> {
        do {
            return .success(try await FeatureBoardDiscussionClient(configuration: configuration)
                .fetchBugs(identity: identity))
        } catch {
            return .failure(error)
        }
    }

    private func loadBugs() async {
        requestGeneration += 1
        let generation = requestGeneration
        isLoading = true
        defer { if generation == requestGeneration { isLoading = false } }
        do {
            let identity = try FeatureBerryIdentity.current(appShortName: configuration.appShortName)
            // Public bugs come from the roadmap; /v1/bugs adds the user's private bugs and unread counts.
            // Its failure (for example a 404 on servers without it) only matters if the roadmap also fails.
            async let roadmap = try? FeatureBoardClient(configuration: configuration).fetchFeatures(identity: identity)
            async let own: Result<[FeatureBoardBug], Error> = fetchOwnBugs(identity: identity)
            let roadmapBugs = await roadmap?.features.filter(\.isBug)
            let ownResult = await own
            guard !Task.isCancelled, generation == requestGeneration else { return }
            if roadmapBugs == nil, case let .failure(error) = ownResult { throw error }
            var merged = (try? ownResult.get()) ?? []
            let known = Set(merged.map(\.id))
            merged += (roadmapBugs ?? []).filter { !known.contains($0.id) }.map { FeatureBoardBug(feature: $0) }
            let values = merged.sorted { $0.id > $1.id }
            bugs = values
            message = nil
        } catch {
            guard !Task.isCancelled, generation == requestGeneration else { return }
            message = error.localizedDescription
        }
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

@MainActor
private struct FeatureBoardNewBugView: View {
    let configuration: FeatureBoardConfiguration
    let onSubmitted: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var description = ""
    @State private var isSubmitting = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Bug title", text: $title)
                    .textInputAutocapitalization(.sentences)
                TextField("Description (optional)", text: $description, axis: .vertical)
                    .lineLimit(3...6)
                if let message { Text(message).foregroundStyle(.red) }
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
    }

    private func submit() async {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !isSubmitting else { return }
        let trimmedDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            guard let identity = try await FeatureBerryIdentity.acceptedIdentity(
                appShortName: configuration.appShortName) else { return }
            try await FeatureBoardDiscussionClient(configuration: configuration).submitBug(
                title: trimmedTitle, description: trimmedDescription.isEmpty ? nil : trimmedDescription,
                identity: identity)
            onSubmitted()
        } catch {
            guard !Task.isCancelled else { return }
            message = error.localizedDescription
        }
    }
}

@MainActor
struct FeatureBoardCommentsSection: View {
    let featureID: Int
    let isBug: Bool
    let configuration: FeatureBoardConfiguration
    @State private var comments: [FeatureBoardComment] = []
    @State private var comment = ""
    @State private var isLoading = false
    @State private var isSubmitting = false
    @State private var message: String?
    @State private var requestGeneration = 0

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
            if let message { Text(message).font(.footnote).foregroundStyle(.red) }
            Button("Refresh comments") { Task { await loadComments() } }
                .disabled(isLoading)
            TextField("Write a comment", text: $comment, axis: .vertical)
                .lineLimit(2...5)
            Button("Add comment") { Task { await submitComment() } }
                .disabled(isLoading || isSubmitting || comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .task { await loadComments() }
    }

    private func loadComments() async {
        requestGeneration += 1
        let generation = requestGeneration
        isLoading = true
        defer { if generation == requestGeneration { isLoading = false } }
        do {
            let identity = try FeatureBerryIdentity.current(appShortName: configuration.appShortName)
            let client = FeatureBoardDiscussionClient(configuration: configuration)
            let values = try await client.fetchComments(featureID: featureID, identity: identity)
            guard !Task.isCancelled, generation == requestGeneration else { return }
            comments = values
            if isBug, let lastAdminComment = values.last(where: \.isAdmin) {
                try await client.markRead(
                    featureID: featureID, lastAdminCommentID: lastAdminComment.id, identity: identity)
            }
            guard !Task.isCancelled, generation == requestGeneration else { return }
            message = nil
        } catch {
            guard !Task.isCancelled, generation == requestGeneration else { return }
            message = error.localizedDescription
        }
    }

    private func submitComment() async {
        guard !isSubmitting else { return }
        let body = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            guard let identity = try await FeatureBerryIdentity.acceptedIdentity(
                appShortName: configuration.appShortName) else { return }
            try await FeatureBoardDiscussionClient(configuration: configuration)
                .submitComment(featureID: featureID, body: body, identity: identity)
            comment = ""
            await loadComments()
        } catch {
            guard !Task.isCancelled else { return }
            message = error.localizedDescription
        }
    }
}
#endif
