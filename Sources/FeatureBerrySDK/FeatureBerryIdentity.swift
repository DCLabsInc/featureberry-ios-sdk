import Foundation
#if canImport(UIKit)
import UIKit
#endif

struct FeatureBerryUserIdentity: Equatable, Sendable {
    let vendorId: String
    let testerName: String
}

enum FeatureBerryIdentityError: LocalizedError {
    case unavailable
    case nameDeclined

    var errorDescription: String? {
        switch self {
        case .unavailable: "The device identifier is unavailable. Unlock the device and try again."
        case .nameDeclined: "Choose a name to continue."
        }
    }
}

enum FeatureBerryIdentity {
    static let usernameKey = "com.featureberry.sdk.testerName"
    static let usernameAcceptedKey = "com.featureberry.sdk.testerNameAccepted"

    /// The device identity. `testerName` is empty until the user accepts a name.
    @MainActor
    static func current(appShortName: String? = nil) throws -> FeatureBerryUserIdentity {
        #if canImport(UIKit)
        return try resolve(
            vendorIdentifier: UIDevice.current.identifierForVendor?.uuidString,
            appShortName: appShortName, defaults: .standard)
        #else
        throw FeatureBerryIdentityError.unavailable
        #endif
    }

    /// Returns the identity with an accepted name, asking the user to accept a suggested name the
    /// first time. Returns nil when the user cancels.
    @MainActor
    static func acceptedIdentity(appShortName: String? = nil) async throws -> FeatureBerryUserIdentity? {
        let identity = try current(appShortName: appShortName)
        if !identity.testerName.isEmpty { return identity }
        #if canImport(UIKit)
        let defaults = UserDefaults.standard
        let initial = try suggestedName(
            vendorIdentifier: identity.vendorId, appShortName: appShortName, defaults: defaults)
        guard let name = await FeatureBerryNamePrompt.requestName(initial: initial, rotate: { previous in
            BoardTesterName.generate(excluding: previous, vendorIdentifier: identity.vendorId)
        }) else { return nil }
        accept(name, defaults: defaults)
        let accepted = FeatureBerryUserIdentity(vendorId: identity.vendorId, testerName: name)
        FeatureBerry.reportReachedForTestingFlags(forceSyncedUpdate: true)
        return accepted
        #else
        throw FeatureBerryIdentityError.unavailable
        #endif
    }

    /// Reads the identity without creating or persisting a name.
    static func resolve(
        vendorIdentifier: String?, appShortName: String? = nil, defaults: UserDefaults
    ) throws -> FeatureBerryUserIdentity {
        let vendorId = try validatedVendorId(vendorIdentifier)
        guard defaults.bool(forKey: usernameAcceptedKey),
              let name = defaults.string(forKey: usernameKey), !name.isEmpty else {
            return FeatureBerryUserIdentity(vendorId: vendorId, testerName: "")
        }
        return FeatureBerryUserIdentity(
            vendorId: vendorId, testerName: BoardTesterName.addingVendorSuffix(to: name, vendorIdentifier: vendorId))
    }

    /// The first name offered to the user: a name from an older SDK version if there is one.
    static func suggestedName(
        vendorIdentifier: String?, appShortName: String? = nil, defaults: UserDefaults
    ) throws -> String {
        let vendorId = try validatedVendorId(vendorIdentifier)
        let previous = defaults.string(forKey: usernameKey)
            ?? appShortName.flatMap { defaults.string(forKey: "featureberry.testerName.\($0)") }
        if let previous, !previous.isEmpty {
            return BoardTesterName.addingVendorSuffix(to: previous, vendorIdentifier: vendorId)
        }
        return BoardTesterName.generate(vendorIdentifier: vendorId)
    }

    /// Stores the accepted name. It cannot be changed afterwards.
    static func accept(_ name: String, defaults: UserDefaults) {
        guard !defaults.bool(forKey: usernameAcceptedKey) else { return }
        defaults.set(name, forKey: usernameKey)
        defaults.set(true, forKey: usernameAcceptedKey)
    }

    private static func validatedVendorId(_ vendorIdentifier: String?) throws -> String {
        guard let vendorIdentifier, let uuid = UUID(uuidString: vendorIdentifier) else {
            throw FeatureBerryIdentityError.unavailable
        }
        let vendorId = uuid.uuidString
        guard vendorId.filter({ $0.isNumber }).count >= 4 else {
            throw FeatureBerryIdentityError.unavailable
        }
        return vendorId
    }
}
