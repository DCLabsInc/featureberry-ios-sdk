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

    var errorDescription: String? {
        "The device identifier is unavailable. Unlock the device and try again."
    }
}

enum FeatureBerryIdentity {
    static let usernameKey = "com.featureberry.sdk.testerName"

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

    static func resolve(
        vendorIdentifier: String?, appShortName: String? = nil, defaults: UserDefaults
    ) throws -> FeatureBerryUserIdentity {
        guard let vendorIdentifier, let uuid = UUID(uuidString: vendorIdentifier) else {
            throw FeatureBerryIdentityError.unavailable
        }
        let vendorId = uuid.uuidString
        guard vendorId.filter({ $0.isNumber }).count >= 4 else {
            throw FeatureBerryIdentityError.unavailable
        }
        let previousName = defaults.string(forKey: usernameKey)
            ?? appShortName.flatMap { defaults.string(forKey: "featureberry.testerName.\($0)") }
        let name: String
        if let previousName, !previousName.isEmpty {
            name = BoardTesterName.addingVendorSuffix(to: previousName, vendorIdentifier: vendorId)
        } else {
            name = BoardTesterName.generate(vendorIdentifier: vendorId)
        }
        defaults.set(name, forKey: usernameKey)
        return FeatureBerryUserIdentity(vendorId: vendorId, testerName: name)
    }
}
