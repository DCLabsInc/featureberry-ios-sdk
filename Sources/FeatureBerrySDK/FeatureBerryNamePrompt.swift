#if canImport(UIKit)
import UIKit

/// Asks the user to accept a suggested tester name the first time they take an action.
@MainActor
enum FeatureBerryNamePrompt {
    private enum Choice { case accept, rotate, cancel }

    private static var inFlight: Task<String?, Never>?

    static func requestName(initial: String, rotate: @escaping (String) -> String) async -> String? {
        if let inFlight { return await inFlight.value }
        let task = Task { @MainActor () -> String? in
            var name = initial
            while true {
                switch await present(name) {
                case .accept: return name
                case .rotate: name = rotate(name)
                case .cancel: return nil
                }
            }
        }
        inFlight = task
        let result = await task.value
        inFlight = nil
        return result
    }

    private static func present(_ name: String) async -> Choice {
        await withCheckedContinuation { continuation in
            guard let presenter = topPresenter() else {
                continuation.resume(returning: .cancel)
                return
            }
            let alert = UIAlertController(
                title: "Your tester name",
                message: "\(name)\n\nThis name is shown with your votes, bug reports, suggestions and feedback. "
                    + "You can't change it after you continue.",
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Rotate", style: .default) { _ in
                continuation.resume(returning: .rotate)
            })
            let accept = UIAlertAction(title: "Accept & Continue", style: .default) { _ in
                continuation.resume(returning: .accept)
            }
            alert.addAction(accept)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in
                continuation.resume(returning: .cancel)
            })
            alert.preferredAction = accept
            presenter.present(alert, animated: true)
        }
    }

    private static func topPresenter() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let window = scene?.windows.first(where: { $0.isKeyWindow && !($0 is PassthroughWindow) })
                ?? scene?.windows.first(where: { !($0 is PassthroughWindow) }),
              var presenter = window.rootViewController else { return nil }
        while let presented = presenter.presentedViewController, !presented.isBeingDismissed {
            presenter = presented
        }
        return presenter
    }
}
#endif
