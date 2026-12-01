import Testing
import Foundation
@testable import FeatureBerrySDK

#if canImport(UIKit) && canImport(ReplayKit)
import ReplayKit
import UIKit

@Suite @MainActor struct PrivacyMaskOverlayTests {
    @Test func swiftUIMaskAnchorRegistersAndUnregisters() {
        let manager = FeatureBerrySessionManager()
        let view = SwiftUIPrivacyMaskView(manager: manager)

        #expect(manager.registeredPrivacyMaskViews.contains { $0 === view })
        #expect(!view.isUserInteractionEnabled)
        view.unregister()
        #expect(manager.registeredPrivacyMaskViews.isEmpty)
    }

    @Test func maskFrameIsClippedToClippingAncestors() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        let container = UIView(frame: CGRect(x: 20, y: 30, width: 100, height: 80))
        container.clipsToBounds = true
        let target = UIView(frame: CGRect(x: 70, y: 20, width: 60, height: 40))
        window.addSubview(container)
        container.addSubview(target)

        #expect(PrivacyMaskOverlay.visibleFrame(for: target, in: window)
            == CGRect(x: 90, y: 50, width: 30, height: 40))
    }

    @Test func maskFrameIsNilWhenFullyClipped() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        let container = UIView(frame: CGRect(x: 20, y: 30, width: 100, height: 80))
        container.clipsToBounds = true
        let target = UIView(frame: CGRect(x: 110, y: 20, width: 60, height: 40))
        window.addSubview(container)
        container.addSubview(target)

        #expect(PrivacyMaskOverlay.visibleFrame(for: target, in: window) == nil)
    }
}

@Suite @MainActor struct SessionCancellationTests {
    @Test func cancellingAnInactiveSessionIsANoOp() async {
        let manager = FeatureBerrySessionManager()
        manager.toggleChecklistItem(key: "item")

        await manager.cancelSession()
        await manager.cancelSession()

        #expect(manager.checkedChecklistItemKeys == ["item"])
    }
}

@Suite struct RecordingStartFailureMessageTests {
    @Test func userDecliningRecordingShowsConciseMessage() {
        let error = NSError(
            domain: RPRecordingErrorDomain,
            code: RPRecordingErrorCode.userDeclined.rawValue)

        #expect(RecordingStartFailureMessage.message(for: error)
            == "You chose not to record the session. You can still submit feedback but may miss out on any associated rewards")
    }

    @Test func otherRecordingFailuresKeepDiagnosticDetails() {
        let error = NSError(
            domain: RPRecordingErrorDomain,
            code: 0,
            userInfo: [NSLocalizedDescriptionKey: "Recorder unavailable"])

        let message = RecordingStartFailureMessage.message(for: error)

        #expect(message.hasPrefix("Recorder unavailable\n\n"))
        #expect(message.contains("You can still submit your feedback without a video."))
    }
}
#endif

@Suite struct DeviceIdentityTests {
    @Test func nameIsEmptyUntilAcceptedThenPersistsAndTracksVendorIDSuffix() throws {
        let suite = "DeviceIdentityTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let vendorId = "12345678-1234-1234-1234-123456789012"
        #expect(try FeatureBerryIdentity.resolve(vendorIdentifier: vendorId, defaults: defaults).testerName.isEmpty)
        #expect(defaults.string(forKey: FeatureBerryIdentity.usernameKey) == nil)

        let suggestion = try FeatureBerryIdentity.suggestedName(vendorIdentifier: vendorId, defaults: defaults)
        #expect(suggestion.hasSuffix("9012"))
        FeatureBerryIdentity.accept(suggestion, defaults: defaults)
        FeatureBerryIdentity.accept("OtherName9012", defaults: defaults)
        let first = try FeatureBerryIdentity.resolve(vendorIdentifier: vendorId, defaults: defaults)
        #expect(first.testerName == suggestion)
        let second = try FeatureBerryIdentity.resolve(
            vendorIdentifier: "12345678-1234-1234-1234-123456785678", defaults: defaults)
        #expect(second.testerName == String(suggestion.dropLast(4)) + "5678")
    }

    @Test func existingAliasIsOnlySuggestedUntilAccepted() throws {
        let suite = "DeviceIdentityTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let vendorId = "12345678-1234-1234-1234-123456789012"
        defaults.set("HappyBunny1234", forKey: "featureberry.testerName.sample")
        #expect(try FeatureBerryIdentity.resolve(
            vendorIdentifier: vendorId, appShortName: "sample", defaults: defaults).testerName.isEmpty)
        #expect(try FeatureBerryIdentity.suggestedName(
            vendorIdentifier: vendorId, appShortName: "sample", defaults: defaults) == "HappyBunny9012")
    }

    @Test func missingOrInvalidVendorIDDoesNotCreateAnIdentity() throws {
        let suite = "DeviceIdentityTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for value in [nil, "invalid", "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"] {
            #expect(throws: FeatureBerryIdentityError.self) {
                try FeatureBerryIdentity.resolve(vendorIdentifier: value, defaults: defaults)
            }
        }
        #expect(defaults.string(forKey: FeatureBerryIdentity.usernameKey) == nil)
    }
}

@Suite struct PayloadTests {
    @Test func multipartContainsPartsAndTerminator() {
        var form = MultipartFormData(boundary: "B")
        form.addField(name: "metadata", value: Data("{}".utf8), mimeType: "application/json")
        form.addField(name: "video", value: Data([1, 2]), filename: "a.mp4", mimeType: "video/mp4")
        let text = String(decoding: form.finalized(), as: UTF8.self)
        #expect(text.contains("name=\"metadata\""))
        #expect(text.contains("filename=\"a.mp4\""))
        #expect(text.hasSuffix("--B--\r\n"))
        #expect(form.contentType == "multipart/form-data; boundary=B")
    }
}

@Suite struct SessionUploaderTests {
    @Test func uploadRequestIncludesVideoFieldAndAPIKey() throws {
        let videoURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("featureberry-test-\(UUID().uuidString).mp4")
        try Data("video-data".utf8).write(to: videoURL)
        defer { try? FileManager.default.removeItem(at: videoURL) }

        let uploader = SessionUploader(
            apiKey: "test-key",
            endpoint: URL(string: "https://portal.featureberry.com/api/sdk/v1/tests/7/video")!)
        let (request, body) = try uploader.makeUploadRequest(videoURL: videoURL)

        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "X-Api-Key") == "test-key")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Content-Type")?.contains("multipart/form-data") == true)
        #expect(body.range(of: Data("name=\"video\"; filename=\"\(videoURL.lastPathComponent)\"".utf8)) != nil)
        #expect(body.range(of: Data("name=\"payload\"".utf8)) == nil)
        #expect(body.range(of: Data("video-data".utf8)) != nil)
    }

    @Test func uploadErrorsIncludeAPIResponseMessage() {
        let error = SessionUploader.error(
            statusCode: 400,
            responseBody: Data(#"{"error":"invalid_result","message":"Missing codeword."}"#.utf8))
        #expect(error.localizedDescription == "Missing codeword.")
    }
}

@Suite struct ClientTests {
    @Test func emptyOrPlaceholderSDKKeyIsRejected() throws {
        let empty = FeatureBerryClient(configuration: .init(apiKey: "  "))
        #expect(throws: FeatureBerryError.invalidSDKKey) {
            try empty.makeRequest(method: "GET", path: "/flags")
        }

        let placeholder = FeatureBerryClient(configuration: .init(apiKey: "$(SDK_API_KEY)"))
        #expect(throws: FeatureBerryError.invalidSDKKey) {
            try placeholder.makeRequest(method: "GET", path: "/flags")
        }
    }

    @Test func resultRequestRejectsInsecureURL() {
        let client = FeatureBerryClient(configuration: .init(apiKey: "key", baseURL: URL(string: "http://example.com")!))
        let result = FeatureBerryTestResult(
            testType: .feature, codeword: "code", vendorId: "vendor", testerName: "Tester1234",
            outcome: nil, feedback: "Feedback", checkedItems: [])
        #expect(throws: FeatureBerryError.invalidURL) { try client.makeResultRequest(result) }
    }

    @Test func requestUsesPortalHostPathAndApiKey() throws {
        let client = FeatureBerryClient(configuration: .init(apiKey: "k123"))
        let req = try client.makeRequest(method: "GET", path: "/tests?limit=5")
        #expect(req.url?.absoluteString == "https://portal.featureberry.com/api/sdk/v1/tests?limit=5")
        #expect(req.value(forHTTPHeaderField: "X-Api-Key") == "k123")
    }

    @Test func resultWithoutVideoUsesJSONRequest() throws {
        let client = FeatureBerryClient(configuration: .init(apiKey: "k123"))
        let result = FeatureBerryTestResult(
            testType: .feature,
            codeword: "code",
            vendorId: "vendor-1", testerName: "HappyBunny9012",
            outcome: nil,
            feedback: "Feedback",
            checkedItems: [])

        let request = try client.makeResultRequest(result)

        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://portal.featureberry.com/api/sdk/v1/tests/results")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "X-Api-Key") == "k123")
        #expect(request.httpBody?.range(of: Data(#""feedback":"Feedback""#.utf8)) != nil)
        #expect(request.httpBody?.range(of: Data(#""deviceModel""#.utf8)) == nil)
    }

    @Test func resultRequestUsesExplicitAppShortName() throws {
        let client = FeatureBerryClient(configuration: .init(apiKey: "k123"))
        let result = FeatureBerryTestResult(
            testType: .feature,
            codeword: "code",
            vendorId: "vendor-1",
            testerName: "HappyBunny9012",
            outcome: nil,
            feedback: "Feedback",
            checkedItems: [])

        let request = try client.makeResultRequest(result, appShortName: "StepDog")
        let json = try #require(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])

        #expect(json["appShortName"] as? String == "StepDog")
    }

    @Test func resultRequestEncodesOptionalTelemetryAtTopLevel() throws {
        let client = FeatureBerryClient(configuration: .init(apiKey: "k123"))
        let result = FeatureBerryTestResult(
            testType: .feature,
            codeword: "code",
            vendorId: "vendor-1", testerName: "HappyBunny9012",
            outcome: "Pass",
            feedback: "Feedback",
            checkedItems: [])
        let telemetry = FeatureBerryDeviceTelemetry(
            deviceModel: "iPhone",
            osVersion: "18.0",
            networkType: "WiFi",
            batteryLevel: 83,
            appVersion: "2.0.0",
            localeLanguage: "en",
            deviceMemoryMb: 8192,
            screenSize: "852 pt")

        let request = try client.makeResultRequest(result, telemetry: telemetry)
        let json = try #require(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])

        #expect(json["deviceModel"] as? String == "iPhone")
        #expect(json["osVersion"] as? String == "18.0")
        #expect(json["networkType"] as? String == "WiFi")
        #expect(json["batteryLevel"] as? Int == 83)
        #expect(json["appVersion"] as? String == "2.0.0")
        #expect(json["localeLanguage"] as? String == "en")
        #expect(json["deviceMemoryMb"] as? Int == 8192)
        #expect(json["screenSize"] as? String == "852 pt")
    }

    @Test func videoEndpointUsesTestRecordId() throws {
        let client = FeatureBerryClient(configuration: .init(apiKey: "k123"))
        #expect(try client.makeVideoRequestURL(testRecordId: 42).absoluteString
            == "https://portal.featureberry.com/api/sdk/v1/tests/42/video")
        let response = try JSONDecoder().decode(
            FeatureBerryClient.TestResultResponse.self,
            from: Data(#"{"testRecordId":42,"status":"passed"}"#.utf8))
        #expect(response.testRecordId == 42)
    }

    @Test func feedbackOnlyResultOmitsOutcome() throws {
        let result = FeatureBerryTestResult(
            testType: .release,
            codeword: "code",
            vendorId: "vendor-1", testerName: "HappyBunny9012",
            outcome: nil,
            feedback: "Feedback",
            checkedItems: ["check-1"],
            appShortName: "StepDog")
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
        #expect(json["appShortName"] as? String == "StepDog")
        #expect(json["testType"] == nil)
        #expect(json["checkedItems"] == nil)
        #expect(json["outcome"] == nil)
    }

    @Test func testResultUsesVendorIdentityWithoutEmail() throws {
        let result = FeatureBerryTestResult(
            testType: .feature,
            codeword: "code",
            vendorId: "vendor-1", testerName: "HappyBunny9012",
            outcome: nil,
            feedback: "Feedback",
            checkedItems: [])
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
        #expect(json["vendorId"] as? String == "vendor-1")
        #expect(json["testerName"] as? String == "HappyBunny9012")
        #expect(json["testerEmail"] == nil)
    }

    @Test func errorBodyDecodes() throws {
        let body = try JSONDecoder().decode(APIErrorBody.self, from: Data(#"{"error":"bad_key","message":"nope"}"#.utf8))
        #expect(body.error == "bad_key")
    }

    @Test func requestErrorsExposeActionableMessages() {
        #expect(FeatureBerryError.api(
            status: 400,
            body: APIErrorBody(error: "invalid_result", message: "Missing codeword.")
        ).localizedDescription == "Missing codeword.")
        #expect(FeatureBerryError.badStatus(500).localizedDescription == "The request failed (HTTP 500).")
    }
}

@Suite struct RecordingLimitsTests {
    @Test func maxDurationKeepsExpectedSizeUnderUploadLimit() {
        let bitsPerSecond = Double(RecordingLimits.videoBitRate + RecordingLimits.audioBitRate)
        let expectedBytes = RecordingLimits.maxDuration * bitsPerSecond / 8
        #expect(expectedBytes < Double(RecordingLimits.maxUploadBytes))
        #expect(RecordingLimits.maxDuration > 60)
    }

    @Test func uploadLimitIsExclusiveOfExactLimit() {
        #expect(!RecordingLimits.exceedsUploadLimit(fileSize: RecordingLimits.maxUploadBytes))
        #expect(RecordingLimits.exceedsUploadLimit(fileSize: RecordingLimits.maxUploadBytes + 1))
    }
}

@Suite struct TestDefinitionTests {
    @Test func definitionRequestTargetsTestsEndpoint() throws {
        let client = FeatureBerryClient(configuration: FeatureBerryConfiguration(apiKey: "k"))
        let request = try client.makeDefinitionRequest(testType: .release, codeword: "a b&c")
        let url = try #require(request.url?.absoluteString)
        #expect(url.hasSuffix("/api/sdk/v1/tests?testType=Release&codeword=a%20b%26c"))
        #expect(request.httpMethod == "GET")
    }

    @Test func decodesShowPassFailFlag() throws {
        let json = #"{"testType":"Feature","codeword":"x","showPassFailButtons":false,"checklist":[]}"#
        let decoded = try JSONDecoder().decode(FeatureBerryClient.TestDefinitionResponse.self, from: Data(json.utf8))
        #expect(decoded.showPassFailButtons == false)
    }

    @Test func decodesRewardFromDefinition() throws {
        let json = #"{"showPassFailButtons":true,"reward":{"description":"Free coffee","groupTitle":"Perks"}}"#
        let decoded = try JSONDecoder().decode(FeatureBerryClient.TestDefinitionResponse.self, from: Data(json.utf8))
        #expect(decoded.reward?.description == "Free coffee")
        #expect(decoded.reward?.groupTitle == "Perks")
    }

    @Test(arguments: [
        #"{"showPassFailButtons":false}"#,
        #"{"showPassFailButtons":false,"reward":null}"#
    ])
    func missingOrNullRewardIsAccepted(json: String) throws {
        let decoded = try JSONDecoder().decode(FeatureBerryClient.TestDefinitionResponse.self, from: Data(json.utf8))
        #expect(decoded.reward == nil)
    }

    @Test func decodesRewardAvailability() throws {
        let json = #"{"showPassFailButtons":true,"reward":{"description":"Coffee","availableCodes":0,"availabilityStatus":"No codes left","totalCodes":5}}"#
        let decoded = try JSONDecoder().decode(FeatureBerryClient.TestDefinitionResponse.self, from: Data(json.utf8))
        #expect(decoded.reward?.availableCodes == 0)
        #expect(decoded.reward?.availabilityStatus == "No codes left")
        #expect(decoded.reward?.totalCodes == 5)
        #expect(decoded.reward?.hasNoCodesLeft == true)
    }

    @Test func testModelDecodesReward() throws {
        let json = #"{"title":"Test","instructions":"Try it.","checklist":[],"showPassFailButtons":false,"reward":{"description":null,"groupTitle":"Prize"}}"#
        let decoded = try JSONDecoder().decode(FeatureBerryTest.self, from: Data(json.utf8))
        #expect(decoded.reward?.description == "Prize")
        #expect(decoded.reward?.groupTitle == "Prize")
    }
}

@Suite struct LiveAppURLTests {
    @Test func parsesValidURLAndRejectsEmptyOrInvalid() {
        #expect(FeatureBerryClient.parseLiveAppURL(Data("https://apps.apple.com/app/id1".utf8))
            == URL(string: "https://apps.apple.com/app/id1"))
        #expect(FeatureBerryClient.parseLiveAppURL(Data("\"https://apps.apple.com/app/id1\"".utf8))
            == URL(string: "https://apps.apple.com/app/id1"))
        #expect(FeatureBerryClient.parseLiveAppURL(Data()) == nil)
        #expect(FeatureBerryClient.parseLiveAppURL(Data("\"\"".utf8)) == nil)
        #expect(FeatureBerryClient.parseLiveAppURL(Data("not a url".utf8)) == nil)
    }

    @Test func requestTargetsTestNowLiveEndpoint() throws {
        let client = FeatureBerryClient(configuration: FeatureBerryConfiguration(apiKey: "k"))
        let url = try client.makeLiveAppRequest(codeword: "a b&c").url?.absoluteString
        #expect(url == "https://portal.featureberry.com/api/testnowlive?codeword=a%20b%26c")
    }
}
