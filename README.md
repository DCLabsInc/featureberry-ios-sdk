# FeatureBerry SDK

FeatureBerrySDK provides a native Feature Board for your app. It can also collect
screen recordings, checklist status, and tester feedback for optional test sessions.

## Requirements

- iOS 18.0 or later
- Xcode with Swift Package Manager support

## Add the package

In Xcode, choose **File > Add Package Dependencies…** and enter:

```text
https://github.com/DCLabsInc/featureberry-ios-sdk
```

Select the `FeatureBerrySDK` library for your app target.

All integration examples below support iOS 18 or later. Shared SDK APIs are
main-actor isolated: call them from the main actor in either SwiftUI or UIKit.

> [!IMPORTANT]
> **Test-session recordings require camera roll access if you want to save them.**
> Add `NSPhotoLibraryAddUsageDescription` to your app's Info.plist (for example,
> "Save your feedback session recording to Photos"). The SDK asks for add-only
> Photos permission and saves the video to the camera roll after a successful
> submission.

Other Info.plist privacy keys depend on which features you enable:

| Key | When it is required |
| --- | --- |
| `NSPhotoLibraryAddUsageDescription` | Required if saving the captured video to Photos. |
| `NSMicrophoneUsageDescription` | Only if microphone recording is enabled (the SDK currently does not record the microphone). |
| `NSCameraUsageDescription` | Only if camera preview/capture is enabled (the SDK currently does not use the camera). |

## Show the Feature Board

The Feature Board is the primary use of this SDK. Add its button to any SwiftUI
view, including a list row or toolbar. Tapping it presents a native sheet with the
roadmap, voting, feature suggestions, and native feature details:

```swift
import FeatureBerrySDK
import SwiftUI

struct SettingsView: View {
    var body: some View {
        List {
            Section("Feature Requests") {
                if let apiKey = FeatureBerryAppConfiguration.apiKey() {
                    FeatureBerryFeatureBoardButton(appShortName: "YOUR_APP_SHORT_NAME", apiKey: apiKey)
                    FeatureBerryTestingSettings {
                        FeatureBerry.userIsTesting = true
                    }
                }
            }
        }
    }
}
```

For a complete native SwiftUI settings section, configure `FeatureBerry` at
startup as shown below, then add this single line inside a `Form` or `List`:

```swift
FeatureBoardSettingsSection(title: "Feedback", releaseCodeword: "YOUR_RELEASE_CODEWORD")
```

The title defaults to `"XXX"`. The section opens the Open and Testing board
tabs and shows their feature counts when nonzero. It refreshes counts when
shown, after the board closes, and when the board loads its roadmap; call
`await FeatureBoardSDK.shared.refreshCounts()` to refresh at other times.
Count-loading errors are shown in the section and available through
`FeatureBoardSDK.shared.errorMessage`. The testing row follows the persisted
`FeatureBerry.userIsTesting` setting. `FeatureBoardSDK.shared.isTestMode` reads
and updates the same setting. **New in v[version]** opens the same What's New
release and reviews flow as `CheckWhatsNew`. Pass the current release codeword as
shown, or omit it if `CheckWhatsNew(releaseCodeword:)` is called after configuration
on each app launch. An explicit codeword takes precedence. If neither is available,
the row shows an error instead of loading an unrelated release. The version comes
from `CFBundleShortVersionString`; if missing, the row says **What's New**.

By default each row opens its page in a sheet. If your settings screen is inside a
`NavigationStack`, pass `presentation: .push` to slide pages in from the right with
the system back button instead. Do not use `.push` outside a `NavigationStack`;
the rows would do nothing.

```swift
FeatureBoardSettingsSection(title: "Feedback", presentation: .push)
```

Customize the row icon, text, count and list-chevron colors per appearance:

```swift
Form {
    FeatureBoardSettingsSection(title: "Feedback")
        .featureBoardSettingsColors(
            iconLight: .pink, iconDark: .white, textLight: .black, textDark: .white,
            countLight: .gray, countDark: .gray,
            chevronLight: .gray, chevronDark: .white)
}
```

Omitted colors keep the system defaults; chevrons default to the system's light
tertiary label color. The section shows rows for bugs, feature requests, testing
and **New in v[version]**, with "Powered by FeatureBerry" underneath.
Report a bug opens the device's bug list. An unread admin-comment count
appears in red on the Report a bug, Feature requests, and Try experimental features
rows. Open a bug or feature request to see its details and comments, or tap **New Bug**
to submit a report with an optional screen recording. The backend filters bug
reports by vendor ID; this is not
secure authentication, as explained below. Open feature-request details also
show comments and let users add comments. Feature, bug, and testing details
render image and video attachments supplied by the API. The bug list refreshes
when opened, when returning from a bug, when the app becomes active, and on
pull-to-refresh; comments have a refresh button. No Apple sign-in or email is
required.

**Backend required:** these discussion features use the proposed API contract
below; they will report errors until the backend implements it.

For UIKit apps, present it from a view controller (for example, in a table
selection handler):

```swift
FeatureBerryFeatureBoard.present(from: self, appShortName: "YOUR_APP_SHORT_NAME", apiKey: apiKey)
```

Both entry points accept `initialTab: .testing` to show the Experimental features list
instead of the default Feature requests list, for example:

```swift
FeatureBerryFeatureBoardButton(
    appShortName: "YOUR_APP_SHORT_NAME", apiKey: apiKey, initialTab: .testing)
```

Here `self` is a `UIViewController`, and `apiKey` is your public SDK API key.
Provide the public SDK API key generated for your app. Never include a privileged
server secret in an iOS app. The board fetches roadmap features from the SDK API,
then submits votes to `/api/sdk/v1/feature-votes` and suggestions to
`/api/sdk/v1/feature-suggestions`. Both include the full device vendor ID and
tester name and receive the public SDK key in the `X-Api-Key` header.

Each settings row opens its own list, with no status tabs: **Report a bug** shows all
public bugs plus the user's own private bugs, **Feature requests** shows non-bug
features that are not testing or shipped, **Experimental features** shows Testing features,
and **Updates** shows shipped features, newest first (by `shippedAt`, `updatedAt`, or
`createdAt` when the roadmap provides one, otherwise highest id first). Bugs are loaded
from the roadmap feed plus `GET /api/sdk/v1/bugs`; if `/v1/bugs` returns an error (such
as 404) public bugs still appear. Only the
Feature requests list has the add (+) button, and the Updates list has no footer.
In the Testing list the checkbox on the left is read-only: a feature is ticked when
the app's own check marks it as reached (see "Reaching a feature" below). Reached
status is stored on the device per app, server, and vendor ID.
Feedback and recording need the feature to be reached. A Testing feature with a codeword accepts feedback,
with an optional screen recording. Enabling Add Video
asks for confirmation before recording; use the floating Stop button to finish
and return to the feature detail. The attached video's duration is shown there;
add feedback and submit it with the video. Successfully submitted features are
marked with a green envelope in the Testing list on this device for the current tester.
The feedback is submitted to the test-results endpoint and the video is attached
to the resulting test record. If the app closes or crashes before
submission completes, reopen the same board after relaunch to recover the pending
recording and, after a crash, its crash log. Pending board recordings must be
resolved before starting another test session. Existing pending recordings can
still be submitted even if they were created before reached tracking. The board
retains submitted Experimental feature feedback on this device and shows it
again when the feature detail is reopened.
footer shows "Voting as" (feature requests), or "Try as" / "Trying as" (testing) with the
tester name, and controls `FeatureBerry.userIsTesting`; the
What's New testing toggle updates the same setting. No name is assigned or shown
until the user first votes, submits a bug, feature, comment or feedback, or turns
testing on. Then a popup suggests a name (a random two-word alias followed by the
last four numeric digits of the vendor ID) with **Rotate** and **Accept & Continue**
buttons. After accepting, the name is stored on the device and cannot be changed.
Requests made before a name is accepted omit `X-FeatureBerry-Tester-Name`. Use
`await FeatureBerry.setUserIsTesting(true)` to enable testing from your own UI so the
popup appears. Board feedback includes
the alias in its feedback text, including when a recording is recovered. Aliases
are generated locally and may collide across devices; globally unique names would
require an API to reserve them.

### Reaching a feature

Wrap code for a feature that is being tested like this:

```swift
if FeatureBerry.Feature("timber-bamboo").Testing {
    // show the new feature
}
```

`.Testing` passes only when the feature's status is Testing and the user is in testing
mode. When it passes, evaluating it marks the feature as reached on the device, ticks
it in the Testing list, and reports it once to the API below. A failed report is retried
on the next launch. Enabling testing mode reports all currently Testing feature
codewords, so a reached record is created with the accepted tester name even before
each flag is evaluated. `.LiveOrUserIsTesting` remains available for code that should pass
for shipped features or opted-in testing features.
No extra host-app call is needed after `.Testing`: `codeword` must match the Experimental
feature returned by `/api/sdk/v1/features`, and the tester must have testing mode enabled.
Reached tracking does not require the tester name to have been accepted: the checkbox
ticks immediately on the device, while the reached API call waits until the tester accepts
a name. Once accepted, the SDK reposts currently Testing feature codewords with `testerName`
so the API can fill in the name by upsert.

**Backend spec: `POST /api/sdk/v1/tests/reached`**

Headers: `X-Api-Key`, `Content-Type: application/json`. Body:

```json
{
  "appShortName": "Walkies",
  "codeword": "timber-bamboo",
  "vendorId": "12345678-1234-1234-1234-123456789012",
  "testerName": "HappyBunny9012",
  "reachedAt": "2026-12-01T13:14:41Z"
}
```

`testerName` is omitted if the user has not accepted a name yet. `reachedAt` must be UTC.
Behavior:

- Upsert by app, codeword and vendorId. Create a Test on the Feature (Feature > Tests
  in the portal) with status Reached, the reach time and device details. A repeat call
  is idempotent: keep the first `reachedAt`, and fill in `testerName` if it was empty.
- Respond `200` or `201` with `{ "testRecordId": 123, "created": true }`
  (`created` is false on repeats). Respond `404` for an unknown codeword or app,
  `400` for invalid input, `401` for a bad key. The SDK ignores the body.
- When `POST /api/sdk/v1/tests/results` arrives for the same app, codeword and vendorId,
  attach the feedback, outcome, video and rewards to that Reached test instead of
  creating a second one (create and mark it Reached if none exists), and return the
  same `testRecordId`.
- Optional: return a per-device `hasReached` in the roadmap feed so a reinstall can
  restore ticks.

### Required vendor identity API changes

The backend must implement these changes; the SDK does not implement the
server. Use HTTPS and the public `X-Api-Key` header, except for roadmap requests,
which send the public key in the `apiKey` query parameter. JSON fields use camelCase.
Identity-bearing requests do not follow redirects, so configure the final HTTPS
API host directly. The SDK no longer uses `/api/sdk/v1/auth/apple`, bearer
sessions, or email. The public `FeatureBerryFeatureSuggestion` initializer now
takes `vendorId` and `testerName` instead of `email`; update existing call sites.

| Method and path | Request and required response |
| --- | --- |
| `GET /api/sdk/roadmap/features?appShortName=...&apiKey=...` | The interactive board and settings counts send `X-FeatureBerry-Vendor-Id` and `X-FeatureBerry-Tester-Name`. Each feature may include `unreadAdminCommentCount` and `attachments`. Count-only callers that do not send an identity must return zero for identity-specific unread counts. |
| `POST /api/sdk/v1/feature-votes` | `{ "appShortName": "...", "codeword": "..." }`; send `X-FeatureBerry-Vendor-Id` and optional `X-FeatureBerry-Tester-Name`; return 2xx. |
| `POST /api/sdk/v1/submissions/features` | `{ "appShortName": "...", "title": "...", "description": "..." }`; description is optional. Send vendor and optional tester identity headers; return 2xx. |
| `POST /api/sdk/v1/submissions/bugs` | `{ "appShortName": "...", "title": "...", "description": "..." }`; description is optional. Send vendor and optional tester identity headers. Return `{ "id": 42 }` (or `{ "bugId": 42 }` / `{ "featureId": 42 }`) when the SDK should attach a video. |
| `POST /api/sdk/v1/bugs/{id}/video` | Multipart form data with a `video` field containing the MP4 recording. Send `X-Api-Key`, the vendor identity headers, and return 2xx. |
| `POST /api/sdk/v1/tests/results` | `{ "appShortName": "...", "codeword": "...", "vendorId": "...", "testerName": "...", "outcome": "pass", "feedback": "..." }`; outcome is optional and must be `pass` or `fail`; feedback is required for fail. Return `{ "testRecordId": 123 }`. |
| `GET /api/sdk/v1/bugs?appShortName=...` | With the identity headers below, return `{ "bugs": [{ "id": 42, "title": "...", "isBug": true, "unreadAdminCommentCount": 1, "attachments": [] }] }`, including any available roadmap detail fields. Filter by app and vendor ID. |
| `GET /api/sdk/v1/features/{id}/comments?appShortName=...` | With identity headers, return `{ "comments": [{ "id": 8, "body": "...", "authorDisplayName": "...", "authorRole": "Admin", "createdAt": "2026-12-01T10:00:00Z" }] }` in chronological order. |
| `POST /api/sdk/v1/features/{id}/comments` | With identity headers, accept `{ "appShortName": "...", "body": "..." }`; return 2xx. |
| `POST /api/sdk/v1/features/{id}/comments/read` | With identity headers, accept `{ "appShortName": "...", "lastAdminCommentId": 8 }`; persist a read marker for the app and vendor ID without marking later comments read. |

Bug and comment requests carry the full ID in `X-FeatureBerry-Vendor-Id` and
the current alias in `X-FeatureBerry-Tester-Name`. Treat the alias as display
metadata, not a unique identifier; it can change or collide. Determine admin
roles through the server's own admin authentication, not client-supplied names.
Keep bug reports out of the public roadmap and filter bug threads by app and
vendor ID. Store unread markers on the server keyed by that same device ID.

Attachments use this optional shape:

```json
{
  "attachments": [
    {
      "url": "https://cdn.example.com/123/photo.jpg",
      "mimeType": "image/jpeg",
      "thumbnailURL": "https://cdn.example.com/123/photo-thumbnail.jpg"
    },
    {
      "url": "https://cdn.example.com/123/reproduction.mp4",
      "mimeType": "video/mp4"
    }
  ]
}
```

`media` is also accepted as the array field name. URLs may be relative to the
configured FeatureBerry base URL. The SDK determines media type from `mimeType`,
`type`, or `kind`, falling back to the URL extension. The existing API responses
need only add these optional fields; inline detail media does not need another
endpoint. Bug recording does require the returned bug ID and video-upload endpoint
above.

**Security and lifecycle:** a vendor ID and the public SDK key are not
credentials. Anyone who obtains or supplies another vendor ID can impersonate
that device and access its bug reports or comments; filtering is not secure
privacy or authorization. The ID is device-specific, does not follow a person
across devices, and may change after all apps from the vendor are removed. It
may be unavailable while a device is locked, in which case the SDK reports an
error rather than inventing an ID. Existing email-based server records cannot be
reliably mapped to a vendor ID without a separate verified migration. Update the
host app's privacy disclosures for transmitting the vendor ID.

## Feature flags and testing mode

Configure feature flags once during startup with your SDK API key and the app's FeatureBerry short
name. The SDK prefetches all feature statuses from `/api/sdk/v1/flags` and caches
them in memory. Pass your app group identifier to share the cache across launches
and app extensions. Call `await FeatureBerry.loadFlags()` when startup must wait
for the latest server values; a failed fetch leaves the cached map available.
Individual Horizon requests still use a seven-minute cache, and the app feature
list is cached for twelve minutes.

**SwiftUI:** Configure from your app's initialization:

```swift
import FeatureBerrySDK
import SwiftUI

@main
struct MyApp: App {
    init() {
        guard let apiKey = FeatureBerryAppConfiguration.apiKey() else {
            fatalError("Missing SDKAPIKey in Info.plist")
        }
        FeatureBerry.configure(
            apiKey: apiKey,
            appShortName: "YOUR_APP_SHORT_NAME",
            appGroupID: "group.com.yourcompany.yourapp")
    }

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
```

**UIKit:** Configure in your app delegate's launch method:

```swift
import FeatureBerrySDK
import UIKit

func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
) -> Bool {
    guard let apiKey = FeatureBerryAppConfiguration.apiKey() else {
        print("Missing SDKAPIKey in Info.plist")
        return false
    }
    FeatureBerry.configure(
        apiKey: apiKey,
        appShortName: "YOUR_APP_SHORT_NAME",
        appGroupID: "group.com.yourcompany.yourapp")
    return true
}
```

Add the UIKit method inside your `AppDelegate`. Both examples configure flags
before using flags or What's New; session configuration is separate.

`.Live` is true when a feature's Horizon status is `Shipped`; `.Testing` is true
when its status is `Testing` and the user has opted in to testing mode.
`.LiveOrUserIsTesting` is true for shipped features, or for testing features
when the user has opted in.
It reads from the prefetched map, falling back to the persisted map and then
`false` when no status is available. If code must wait for the initial network
fetch, call `await FeatureBerry.loadFlags()` before reading the flag.
The app controls `FeatureBerry.userIsTesting`; starting a configured test session
also enables it. Configuring the SDK, backgrounding, and finishing a session do
not change it. The setting defaults to `false` and is stored on the device across
app launches. The Feature Board and What's New toggles use the same setting as
the app, so a change in any of them updates the others. Read or set
`FeatureBerry.userIsTesting` on the main actor; `FeatureBerry.isTestingSessionEnabled`
is a read-only alias. For example, the provided settings button delegates the
choice to the app:

```swift
FeatureBerryTestingSettings(tint: .pink) {
    FeatureBerry.userIsTesting = true
}
```

For UIKit, enable testing from a button action and refresh the view explicitly:

```swift
@IBAction private func enableTesting(_ sender: UIButton) {
    FeatureBerry.userIsTesting = true
    updateFeatureViews()
}

private func updateFeatureViews() {
    darkModeButton.isHidden = !FeatureBerry.Feature("dark-mode").Live
    checkoutButton.isHidden = !FeatureBerry.Feature("new-checkout").LiveOrUserIsTesting
}
```

The buttons are outlets in your view controller. Since an uncached status
initially evaluates to `false`, fetch statuses before updating the UI:

```swift
Task { @MainActor in
    do {
        try await FeatureBerry.refreshFeature(codeword: "dark-mode")
        try await FeatureBerry.refreshFeature(codeword: "new-checkout")
        updateFeatureViews()
    } catch {
        print("Unable to refresh features: \(error)")
    }
}
```

In SwiftUI, keep a local value for the UI and update it after loading the status
or changing testing mode:

```swift
struct CheckoutFeatureView: View {
    @State private var showCheckout = false

    var body: some View {
        VStack {
            if showCheckout {
                Text("New checkout is available")
            }
            FeatureBerryTestingSettings {
                FeatureBerry.userIsTesting = true
                updateFeature()
            }
        }
        .task {
            do {
                try await FeatureBerry.refreshFeature(codeword: "new-checkout")
                updateFeature()
            } catch {
                print("Unable to refresh feature: \(error)")
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: FeatureBerry.userIsTestingChangedNotification
        )) { _ in
            updateFeature()
        }
    }

    @MainActor private func updateFeature() {
        showCheckout = FeatureBerry.Feature("new-checkout").LiveOrUserIsTesting
    }
}
```

If testing mode can change elsewhere, observe
`FeatureBerry.userIsTestingChangedNotification` as above to refresh multiple
views, or use `FeatureBerry.onUserIsTestingChanged` for a single app-wide
callback. Both are delivered on the main actor after the new value is stored;
assigning the same value again does not notify. Clear or replace the callback
when no longer needed. Flag status changes themselves do not automatically
notify SwiftUI or UIKit; update the UI after an explicit refresh.

Call `FeatureBerry.refreshFeature(codeword:force:)` to explicitly refresh an
individual status, or `FeatureBerry.refreshFeatures(force:)` to fetch the app's
feature list.

### What's New

After configuring feature flags, call `FeatureBerry.CheckWhatsNew(releaseCodeword:)`
on the main actor. The SDK fetches the published release and presents its shipped
and testing features, including a testing-mode toggle. Continue opens showcased
reviews and offers an App Store review request; Apple decides whether to show the
review prompt. No test session or screen recording starts automatically.

**UIKit:** Call from a view controller after it is visible:

```swift
override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)

    FeatureBerry.CheckWhatsNew(releaseCodeword: "YOUR_RELEASE_CODEWORD")
}
```

**SwiftUI:** Call from a visible view:

```swift
struct WhatsNewHost: View {
    var body: some View {
        Text("Welcome")
            .onAppear {
                FeatureBerry.CheckWhatsNew(releaseCodeword: "YOUR_RELEASE_CODEWORD")
            }
    }
}
```

Set `ShowWhatsNewAlways` to the integer `1` in the host app's Info.plist to show
the What's New sheet every time `CheckWhatsNew(releaseCodeword:)` is called,
regardless of the app bundle version.

The first call and changes to either `CFBundleShortVersionString` or
`CFBundleVersion` trigger a check. A successful empty release is recorded without
showing a sheet; a nonempty release is recorded when the sheet appears. Network
errors and unavailable presentation do not mark the version as checked. Errors
are logged under the `com.featureberry.sdk` / `WhatsNew` category; call again
when the app is ready to retry. The SDK requires one active scene with a key
window and no other modal; it waits briefly for the UI to become ready.

The endpoints `/api/sdk/v1/releases/whatsnew` and `/api/sdk/v1/reviews/showcased`
must accept the app's non-admin SDK key. Never embed an owner/admin key.
For a custom UI, the previous data-only check is now called
`try await FeatureBerry.fetchWhatsNewData(releaseCodeword:)`; it retains its
original feature-list and horizon behavior and has separate version tracking.
Existing `try await FeatureBerry.CheckWhatsNew(...)` integrations should migrate
to that method or remove their custom presentation and use the one-call flow.

The Feature Board only starts recording when the user explicitly enables Add Video
and confirms. It does not require `FeatureBerrySessionManager.configure(...)` or
`startSession(presentingFrom:)`.

## Optional: configure and start a test session

Use the main actor to start a session. The SDK waits briefly (about 2.5 seconds
at most) for a foreground-active scene and a presenter attached to a window.
Start again after a session completes to run another test; shaking the device
does not start a session.

Configure the shared session manager before offering the session flow to users.
Use an API key appropriate for a client app (never embed a privileged server
secret), and provide the test type and codeword supplied by FeatureBerry,
along with the checklist items to show testers.
The test type is `.feature` or `.release`.

**UIKit:** Configure when your app is ready, then start from a visible view controller:

```swift
import FeatureBerrySDK
import UIKit

final class FeedbackViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()

        guard let apiKey = FeatureBerryAppConfiguration.apiKey() else {
            assertionFailure("Missing SDKAPIKey in Info.plist; see Config.template.xcconfig")
            return
        }

        FeatureBerrySessionManager.shared.configure(
            apiKey: apiKey,
            testType: .feature,
            codeword: "YOUR_CODEWORD",
            checklistItems: [
                "Sign in",
                "Add a dog walk",
                "Review walk history"
            ]
        )

    }

    @IBAction private func startTest(_ sender: UIButton) {
        FeatureBerrySessionManager.shared.startSession(presentingFrom: self)
    }
}
```

Connect the action to a button in your UI. **SwiftUI:** Configure the same
manager before offering the button, then add the SDK's presenter button to a
visible view:

```swift
import FeatureBerrySDK
import SwiftUI

struct FeedbackView: View {
    @State private var isConfigured = false

    var body: some View {
        FeatureBerrySessionButton(title: "Start a test")
            .disabled(!isConfigured)
            .task {
                guard let apiKey = FeatureBerryAppConfiguration.apiKey() else {
                    print("Missing SDKAPIKey in Info.plist")
                    return
                }
                FeatureBerrySessionManager.shared.configure(
                    apiKey: apiKey,
                    testType: .feature,
                    codeword: "YOUR_CODEWORD",
                    checklistItems: ["Sign in", "Add a dog walk", "Review walk history"]
                )
                isConfigured = true
            }
    }
}
```

Configure once in app setup when possible. The button uses a presenter attached
to its own view hierarchy, so place it in the scene that should show the session.
Do not offer it until configuration is complete.

### Masking private information in recordings

Register any views that display personal or otherwise sensitive information
before starting a session. The SDK covers each registered view with an opaque
black mask during recording; the mask is also visible on screen while recording.
Masks follow their views as the layout changes and are removed when recording
stops.

**UIKit:**

```swift
let sessionManager = FeatureBerrySessionManager.shared
sessionManager.registerPrivacyMask(for: emailTextField)
sessionManager.startSession(presentingFrom: self)
```

Call `unregisterPrivacyMask(for:)` when a view should no longer be masked.

**SwiftUI:** Apply the modifier to every sensitive region:

```swift
Text(userEmail)
    .featureBerryPrivacyMask()
```

The modifier registers a transparent UIKit view covering its rectangular layout
bounds and unregisters it when removed from the hierarchy. Apply it after
padding or other layout modifiers whose area must also be covered. It does not
mask content outside those bounds, separate overlays, or other sensitive views.
Sensitive views must be present and registered before recording starts so masks
are in place before the first captured frame. Verify coverage on device for your
layout, especially animations, transforms, and overlapping content.

If a test session is interrupted by a crash, the SDK can include the crash log
when the developer submits feedback after relaunching the app.

### Keeping the API key out of source control

1. Copy `Config.template.xcconfig` to `Config.xcconfig` (git-ignored) in your
   app's project root and set `SDK_API_KEY = your_actual_key_here`.
2. Assign `Config.xcconfig` to your target's build configurations
   (Project > Info > Configurations).
3. Add `SDKAPIKey` = `$(SDK_API_KEY)` to your app's Info.plist.
4. Add `Config.xcconfig` to `.gitignore`. Commit only the template, and have
   teammates copy it.

After a user starts a session, the SDK asks for confirmation before recording the
app's screen with ReplayKit and displays a floating button for the session menu.
Choose **Cancel** in that menu to stop the session and discard its local recording
without submitting feedback. Cancellation cannot undo an earlier submission or
remove a recovered recording already saved to Photos. The **X** closes the menu
and leaves the session running.

## Checklist items

Checklist items are provided statically through the `checklistItems` argument of
`FeatureBerrySessionManager.shared.configure(...)`. They are **not** pulled
dynamically from the FeatureBerry API. Each item is shown to the tester as a tick
box, and the item text is submitted as the checked item identifier.

To tick an item automatically when the corresponding action completes in your
app, call `tickChecklistItem(at:)` on the shared session manager. The index is
zero-based and matches the item's position in the `checklistItems` array passed
to `configure`:

```swift
// checklistItems: ["Sign in", "Add a dog walk", "Review walk history"]
func didAddDogWalk() {
    FeatureBerrySessionManager.shared.tickChecklistItem(at: 1)
}
```

Call this while a session is active. Invalid indices and calls outside an active
session are ignored. The tester can still manually untick an automatically
checked item in the session menu.

## Recording limits

The portal accepts videos up to 100 MB. The SDK records at a fixed 1 Mbps bitrate (downscaled to at most 1280 px on the long side) and
automatically stops recording after about 10 minutes 40 seconds, showing an
alert and then the session menu. If a finished recording is still over 100 MB,
the video is not uploaded; the feedback is still submitted, the video is saved
to Photos, and the tester is told to upload it manually from their library.

## Submission behavior

The session menu shows **Pass** and **Fail** buttons. Validation is enforced before submission:

- Pass requires all checklist items to be ticked.
- Fail requires feedback text.
- Feedback-only submissions omit `outcome`.
- The SDK supplies the vendor ID and generated tester name; no email is required.

On submit, the SDK will post results to:

- `POST https://portal.featureberry.com/api/sdk/v1/tests/results`

Payload (JSON) includes test type, codeword, vendor ID, tester name, optional outcome,
optional feedback, and checked checklist keys. The response contains a
`testRecordId`. The session recording, when available, is then uploaded as
`multipart/form-data` in a field named `video` to:

- `POST https://portal.featureberry.com/api/sdk/v1/tests/{testRecordId}/video`

If submission or the video upload fails, the SDK shows an alert with the full
error text and a **Copy to clipboard** button. Note that a failed video upload
happens after the result was recorded.

### Device telemetry

The SDK includes available device telemetry with each test result: device model,
iOS version, network type, battery level, host app version, device language,
physical memory, and screen diagonal in points. These optional values are sent
as top-level fields with the result; values that are unavailable are omitted.
No location data is collected.

Never log or expose your API key in client-side diagnostics.
