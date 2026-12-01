import Foundation

/// Body of `POST /api/sdk/v1/tests/reached`.
struct FeatureBerryReachedRequest: Encodable, Sendable {
    let appShortName: String
    let codeword: String
    let vendorId: String
    let testerName: String?
    let reachedAt: String
}

extension FeatureBerry {
    /// Posted on the main actor when a feature is newly marked as reached on this device.
    static let featureReachedNotification = Notification.Name("FeatureBerry.featureReached")

    static let reachedPath = "/tests/reached"

    /// Marks a Testing feature as reached on this device and tells FeatureBerry once. Failed reports
    /// are retried the next time the feature is evaluated.
    static func reportReached(_ codeword: String) {
        let codeword = codeword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !codeword.isEmpty, !handledReached.contains(codeword),
              let client, let flagClient else { return }

        guard let identity = try? FeatureBerryIdentity.current(appShortName: client.appShortName) else { return }
        if identity.testerName.isEmpty {
            let appShortName = client.appShortName
            Task { @MainActor in
                guard let identity = try? await FeatureBerryIdentity.acceptedIdentity(appShortName: appShortName),
                      !identity.testerName.isEmpty
                else { return }
                reportReached(codeword)
            }
            return
        }
        handledReached.insert(codeword)

        let reached = ReachedFeatures(
            appShortName: client.appShortName, baseURL: client.baseURL, vendorId: identity.vendorId,
            defaults: flagDefaults)
        let synced = ReachedFeatures(
            appShortName: client.appShortName, baseURL: client.baseURL, vendorId: identity.vendorId,
            defaults: flagDefaults, namespace: "featureberry.reachedSynced")
        if !reached.codewords.contains(codeword) {
            reached.setReached(true, for: codeword)
            NotificationCenter.default.post(name: featureReachedNotification, object: nil)
        }
        guard !synced.codewords.contains(codeword) else { return }

        let appShortName = client.appShortName
        Task {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            let body = FeatureBerryReachedRequest(
                appShortName: appShortName, codeword: codeword, vendorId: identity.vendorId,
                testerName: identity.testerName.isEmpty ? nil : identity.testerName,
                reachedAt: formatter.string(from: Date()))
            do {
                _ = try await flagClient.send(method: "POST", path: reachedPath, body: JSONEncoder().encode(body))
                synced.setReached(true, for: codeword)
            } catch {
                // Not marked as synced, so the next launch reports it again.
            }
        }
    }
}
