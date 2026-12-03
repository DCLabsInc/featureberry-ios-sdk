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
    static func reportReached(_ codeword: String, forceSyncedUpdate: Bool = false) {
        let codeword = codeword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !codeword.isEmpty else { return }

        if let client {
            markLocallyReached(appShortName: client.appShortName, baseURL: client.baseURL, codeword: codeword)
        }
        NotificationCenter.default.post(name: featureReachedNotification, object: codeword)

        guard let client, let flagClient else { return }

        guard let identity = try? FeatureBerryIdentity.current(appShortName: client.appShortName) else { return }

        let reached = ReachedFeatures(
            appShortName: client.appShortName, baseURL: client.baseURL, vendorId: identity.vendorId,
            defaults: flagDefaults)
        let synced = ReachedFeatures(
            appShortName: client.appShortName, baseURL: client.baseURL, vendorId: identity.vendorId,
            defaults: flagDefaults, namespace: "featureberry.reachedSynced")
        if !reached.codewords.contains(codeword) {
            reached.setReached(true, for: codeword)
        }

        // Reached state is local and immediate. The API requires a tester name, so wait until
        // the user has accepted one before sending or updating the reached record.
        guard !identity.testerName.isEmpty else { return }

        guard forceSyncedUpdate || (!handledReached.contains(codeword) && !synced.codewords.contains(codeword)) else {
            return
        }
        handledReached.insert(codeword)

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
