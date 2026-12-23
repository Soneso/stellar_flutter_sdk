//
//  SmartAccountWebAuthnPluginTests.swift
//  stellar_flutter_sdkTests
//
//  Copyright (c) 2026 Soneso. All rights reserved.
//
//  Run procedure: run via `xcodebuild test` against the example app's
//  `RunnerTests` target; `swift test` cannot resolve the `Flutter` framework.
//

import AuthenticationServices
import Flutter
import XCTest
@testable import stellar_flutter_sdk

/// Counts the controller calls the plugin makes.
private final class ControllerCalls {
    var performRequests = 0
    var cancel = 0
}

/// Controller that shows no system sheet. `cancel()` reports
/// `ASAuthorizationError.canceled` to the delegate synchronously, as the
/// system may.
private final class RecordingController: ASAuthorizationController {
    var calls: ControllerCalls?

    override func performRequests() {
        calls?.performRequests += 1
    }

    override func cancel() {
        calls?.cancel += 1
        autoreleasepool {
            delegate?.authorizationController?(
                controller: self,
                didCompleteWithError: ASAuthorizationError(.canceled)
            )
        }
    }
}

final class SmartAccountWebAuthnPluginTests: XCTestCase {

    // ========================================================================
    // Helpers
    // ========================================================================

    /// Invokes `handle()` synchronously and returns the value passed to
    /// the `FlutterResult` callback. Uses an `XCTestExpectation` so a
    /// missing callback fails the test instead of hanging the suite.
    private func invoke(
        _ plugin: SmartAccountWebAuthnPlugin,
        method: String,
        arguments: Any?,
        timeout: TimeInterval = 1.0
    ) -> Any? {
        let expectation = self.expectation(description: "FlutterResult for \(method)")
        var captured: Any?
        let call = FlutterMethodCall(methodName: method, arguments: arguments)
        plugin.handle(call: call) { value in
            captured = value
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: timeout)
        return captured
    }

    /// An `authenticate` request on a plugin whose controller records its
    /// calls. Holds the controller and its delegate weakly, keeps the
    /// timeout work item, and collects the results the request delivers.
    private final class RecordedRequest {
        let plugin = SmartAccountWebAuthnPlugin()
        let calls = ControllerCalls()
        weak var controller: RecordingController?
        weak var delegate: AnyObject?
        var timeoutWorkItem: DispatchWorkItem?
        var results: [Any?] = []

        /// With `heldTimeout`, the request starts off the main thread, so its
        /// presentation waits in the main queue, and its timeout runs only
        /// when the test performs `timeoutWorkItem`.
        init(timeoutMs: Int, expectation: XCTestExpectation, heldTimeout: Bool = false) {
            plugin.makeController = { [calls, weak self] request in
                let created = RecordingController(authorizationRequests: [request])
                created.calls = calls
                self?.controller = created
                return created
            }
            plugin.scheduleTimeout = { [weak self] deadline, workItem in
                self?.timeoutWorkItem = workItem
                if !heldTimeout {
                    DispatchQueue.main.asyncAfter(deadline: deadline, execute: workItem)
                }
            }
            let args: [String: Any] = [
                "rpId": "example.com",
                "challenge": FlutterStandardTypedData(bytes: Data([0x01, 0x02, 0x03])),
                "timeout": timeoutMs,
            ]
            let start = {
                autoreleasepool {
                    self.plugin.handle(
                        call: FlutterMethodCall(methodName: "authenticate", arguments: args)
                    ) { [weak self] value in
                        self?.results.append(value)
                        expectation.fulfill()
                    }
                    self.delegate = self.controller?.delegate
                }
            }
            if heldTimeout {
                let started = DispatchSemaphore(value: 0)
                DispatchQueue.global().async {
                    start()
                    started.signal()
                }
                started.wait()
            } else {
                start()
            }
        }
    }

    // ========================================================================
    // authorization request: timeout and dismissal
    // ========================================================================

    func test_timeout_after_presentation_dismisses_sheet_and_reports_timeout_once() {
        let expectation = self.expectation(description: "FlutterResult")
        let request = RecordedRequest(timeoutMs: 50, expectation: expectation)
        XCTAssertEqual(request.calls.performRequests, 1)
        XCTAssertNotNil(request.delegate)

        wait(for: [expectation], timeout: 2.0)

        XCTAssertEqual(request.calls.cancel, 1)
        XCTAssertEqual(request.results.count, 1)
        let error = request.results.first as? FlutterError
        XCTAssertEqual(error?.code, "WEBAUTHN_AUTHENTICATION_FAILED")
        XCTAssertEqual(error?.message, "WebAuthn operation timed out after 50ms")
        XCTAssertNil(request.controller)
        XCTAssertNil(request.delegate)
    }

    func test_timeout_before_presentation_ends_request_without_presenting() {
        let expectation = self.expectation(description: "FlutterResult")
        let request = RecordedRequest(
            timeoutMs: 60_000,
            expectation: expectation,
            heldTimeout: true
        )
        // The presentation waits in the main queue; the timeout runs first.
        XCTAssertEqual(request.calls.performRequests, 0)
        request.timeoutWorkItem?.perform()
        wait(for: [expectation], timeout: 1.0)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        XCTAssertEqual(request.calls.performRequests, 0)
        XCTAssertEqual(request.calls.cancel, 0)
        XCTAssertEqual(request.results.count, 1)
        let error = request.results.first as? FlutterError
        XCTAssertEqual(error?.code, "WEBAUTHN_AUTHENTICATION_FAILED")
        XCTAssertEqual(error?.message, "WebAuthn operation timed out after 60000ms")
        XCTAssertNil(request.controller)
        XCTAssertNil(request.delegate)
    }

    func test_error_before_timeout_reports_mapped_error_and_keeps_sheet_alone() {
        let expectation = self.expectation(description: "FlutterResult")
        let request = RecordedRequest(timeoutMs: 50, expectation: expectation)
        autoreleasepool {
            guard let controller = request.controller,
                  let delegate = controller.delegate else {
                return XCTFail("Expected a presented controller with a delegate")
            }
            delegate.authorizationController?(
                controller: controller,
                didCompleteWithError: ASAuthorizationError(.failed)
            )
            delegate.authorizationController?(
                controller: controller,
                didCompleteWithError: ASAuthorizationError(.canceled)
            )
        }

        wait(for: [expectation], timeout: 1.0)
        XCTAssertEqual(request.timeoutWorkItem?.isCancelled, true)
        XCTAssertNil(request.controller)
        XCTAssertNil(request.delegate)
        // Past the 50 ms timeout: the ended request is neither cancelled nor
        // answered again.
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        XCTAssertEqual(request.calls.performRequests, 1)
        XCTAssertEqual(request.calls.cancel, 0)
        XCTAssertEqual(request.results.count, 1)
        let error = request.results.first as? FlutterError
        XCTAssertEqual(error?.code, "WEBAUTHN_AUTHENTICATION_FAILED")
        XCTAssertTrue(
            error?.message?.hasPrefix("Authenticator operation failed:") == true,
            "Expected the mapped failure, got: \(String(describing: error?.message))"
        )
    }

    // ========================================================================
    // register: argument validation
    // ========================================================================

    func test_register_missing_arguments_map_returns_registration_failed() {
        let plugin = SmartAccountWebAuthnPlugin()
        let result = invoke(plugin, method: "register", arguments: "not a map")
        let error = result as? FlutterError
        XCTAssertNotNil(error, "Expected FlutterError, got: \(String(describing: result))")
        XCTAssertEqual(error?.code, "WEBAUTHN_REGISTRATION_FAILED")
        XCTAssertTrue(
            error?.message?.contains("Invalid arguments") == true,
            "Expected message to mention invalid arguments, got: \(String(describing: error?.message))"
        )
    }

    func test_register_missing_rpId_returns_registration_failed() {
        let plugin = SmartAccountWebAuthnPlugin()
        let args: [String: Any?] = [
            "rpName": "Test RP",
            "challenge": FlutterStandardTypedData(bytes: Data([0x01, 0x02, 0x03])),
            "userId": FlutterStandardTypedData(bytes: Data([0x10, 0x11])),
            "userName": "alice",
        ]
        let result = invoke(plugin, method: "register", arguments: args)
        let error = result as? FlutterError
        XCTAssertEqual(error?.code, "WEBAUTHN_REGISTRATION_FAILED")
        XCTAssertTrue(error?.message?.contains("rpId") == true)
    }

    func test_register_empty_rpId_returns_registration_failed() {
        let plugin = SmartAccountWebAuthnPlugin()
        let args: [String: Any?] = [
            "rpId": "",
            "rpName": "Test RP",
            "challenge": FlutterStandardTypedData(bytes: Data([0x01])),
            "userId": FlutterStandardTypedData(bytes: Data([0x10])),
            "userName": "alice",
        ]
        let result = invoke(plugin, method: "register", arguments: args)
        let error = result as? FlutterError
        XCTAssertEqual(error?.code, "WEBAUTHN_REGISTRATION_FAILED")
        XCTAssertTrue(error?.message?.contains("rpId") == true)
    }

    func test_register_missing_rpName_returns_registration_failed() {
        let plugin = SmartAccountWebAuthnPlugin()
        let args: [String: Any?] = [
            "rpId": "example.com",
            "challenge": FlutterStandardTypedData(bytes: Data([0x01])),
            "userId": FlutterStandardTypedData(bytes: Data([0x10])),
            "userName": "alice",
        ]
        let result = invoke(plugin, method: "register", arguments: args)
        let error = result as? FlutterError
        XCTAssertEqual(error?.code, "WEBAUTHN_REGISTRATION_FAILED")
        XCTAssertTrue(error?.message?.contains("rpName") == true)
    }

    func test_register_missing_challenge_returns_registration_failed() {
        let plugin = SmartAccountWebAuthnPlugin()
        let args: [String: Any?] = [
            "rpId": "example.com",
            "rpName": "Test RP",
            "userId": FlutterStandardTypedData(bytes: Data([0x10])),
            "userName": "alice",
        ]
        let result = invoke(plugin, method: "register", arguments: args)
        let error = result as? FlutterError
        XCTAssertEqual(error?.code, "WEBAUTHN_REGISTRATION_FAILED")
        XCTAssertTrue(error?.message?.contains("challenge") == true)
    }

    func test_register_missing_userId_returns_registration_failed() {
        let plugin = SmartAccountWebAuthnPlugin()
        let args: [String: Any?] = [
            "rpId": "example.com",
            "rpName": "Test RP",
            "challenge": FlutterStandardTypedData(bytes: Data([0x01])),
            "userName": "alice",
        ]
        let result = invoke(plugin, method: "register", arguments: args)
        let error = result as? FlutterError
        XCTAssertEqual(error?.code, "WEBAUTHN_REGISTRATION_FAILED")
        XCTAssertTrue(error?.message?.contains("userId") == true)
    }

    func test_register_missing_userName_returns_registration_failed() {
        let plugin = SmartAccountWebAuthnPlugin()
        let args: [String: Any?] = [
            "rpId": "example.com",
            "rpName": "Test RP",
            "challenge": FlutterStandardTypedData(bytes: Data([0x01])),
            "userId": FlutterStandardTypedData(bytes: Data([0x10])),
        ]
        let result = invoke(plugin, method: "register", arguments: args)
        let error = result as? FlutterError
        XCTAssertEqual(error?.code, "WEBAUTHN_REGISTRATION_FAILED")
        XCTAssertTrue(error?.message?.contains("userName") == true)
    }

    // ========================================================================
    // authenticate: argument validation
    // ========================================================================

    func test_authenticate_missing_arguments_map_returns_authentication_failed() {
        let plugin = SmartAccountWebAuthnPlugin()
        let result = invoke(plugin, method: "authenticate", arguments: 42)
        let error = result as? FlutterError
        XCTAssertEqual(error?.code, "WEBAUTHN_AUTHENTICATION_FAILED")
        XCTAssertTrue(
            error?.message?.contains("Invalid arguments") == true
        )
    }

    func test_authenticate_missing_rpId_returns_authentication_failed() {
        let plugin = SmartAccountWebAuthnPlugin()
        let args: [String: Any?] = [
            "challenge": FlutterStandardTypedData(bytes: Data([0x01])),
        ]
        let result = invoke(plugin, method: "authenticate", arguments: args)
        let error = result as? FlutterError
        XCTAssertEqual(error?.code, "WEBAUTHN_AUTHENTICATION_FAILED")
        XCTAssertTrue(error?.message?.contains("rpId") == true)
    }

    func test_authenticate_empty_rpId_returns_authentication_failed() {
        let plugin = SmartAccountWebAuthnPlugin()
        let args: [String: Any?] = [
            "rpId": "",
            "challenge": FlutterStandardTypedData(bytes: Data([0x01])),
        ]
        let result = invoke(plugin, method: "authenticate", arguments: args)
        let error = result as? FlutterError
        XCTAssertEqual(error?.code, "WEBAUTHN_AUTHENTICATION_FAILED")
        XCTAssertTrue(error?.message?.contains("rpId") == true)
    }

    func test_authenticate_missing_challenge_returns_authentication_failed() {
        let plugin = SmartAccountWebAuthnPlugin()
        let args: [String: Any?] = [
            "rpId": "example.com",
        ]
        let result = invoke(plugin, method: "authenticate", arguments: args)
        let error = result as? FlutterError
        XCTAssertEqual(error?.code, "WEBAUTHN_AUTHENTICATION_FAILED")
        XCTAssertTrue(error?.message?.contains("challenge") == true)
    }

    // ========================================================================
    // dispatch: unknown methods
    // ========================================================================

    func test_unknown_method_returns_method_not_implemented() {
        let plugin = SmartAccountWebAuthnPlugin()
        let result = invoke(plugin, method: "no.such.method", arguments: nil)
        // FlutterMethodNotImplemented is a sentinel singleton; identity
        // comparison is the contract Flutter callers rely on.
        XCTAssertTrue(
            (result as AnyObject) === FlutterMethodNotImplemented as AnyObject,
            "Expected FlutterMethodNotImplemented, got: \(String(describing: result))"
        )
    }
}
