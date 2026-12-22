/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

import XCTest
import AppKit
import Vision

/// What the screen itself shows, read back with text recognition. The settings,
/// shortcut, sidebar and notification journeys are the `settings*`,
/// `modal-containment`, `sidebar` and `notification-center` scenarios of
/// scripts/e2e and the TakoDesktop*UITests classes.
final class TakoFeatureJourneysUITests: TakoDesktopDesignCase {

    // MARK: - Screen Content Observation & Header Visibility Probe (Row 63 Scope)

    enum ScreenObservationError: LocalizedError {
        case imageConversionFailed
        case visionRecognitionFailed(String)
        case windowROICropFailed(CGRect)

        var errorDescription: String? {
            switch self {
            case .imageConversionFailed:
                return "Failed to convert NSImage to CGImage representation"
            case .visionRecognitionFailed(let reason):
                return "Vision text recognition request failed: \(reason)"
            case .windowROICropFailed(let rect):
                return "Failed to crop screenshot CGImage to window ROI rect \(rect)"
            }
        }
    }

    /// Extracts recognized text candidates and their bounding boxes from a CGImage via Vision framework.
    /// Throws explicit errors if Vision processing fails or if the callback receives an error,
    /// ensuring OCR failure is never misinterpreted as absent content in negative controls.
    private func extractRecognizedText(from cgImage: CGImage) throws -> [(text: String, box: CGRect)] {
        var results: [(text: String, box: CGRect)] = []
        var callbackError: Error?

        let request = VNRecognizeTextRequest { req, error in
            if let error = error {
                callbackError = error
                return
            }
            guard let observations = req.results as? [VNRecognizedTextObservation] else { return }
            for obs in observations {
                if let candidate = obs.topCandidates(1).first {
                    results.append((candidate.string, obs.boundingBox))
                }
            }
        }
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            throw ScreenObservationError.visionRecognitionFailed(error.localizedDescription)
        }

        if let callbackError = callbackError {
            throw ScreenObservationError.visionRecognitionFailed(callbackError.localizedDescription)
        }

        return results
    }

    /// Crops a full-screen screenshot CGImage to the bounding ROI of the target window in screen coordinates.
    /// Throws explicit errors if conversion or cropping fails.
    private func cropToWindowROI(screenshot: XCUIScreenshot, window: XCUIElement) throws -> CGImage {
        guard let fullCGImage = screenshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw ScreenObservationError.imageConversionFailed
        }

        let windowFrame = window.frame
        // NSImage's nominal size can be pixel-sized. AX frames use display
        // points, so derive Retina scaling from the actual display bounds.
        let displayBounds = CGDisplayBounds(CGMainDisplayID())
        let screenWidthPts = displayBounds.width
        let screenHeightPts = displayBounds.height
        guard screenWidthPts > 0, screenHeightPts > 0 else {
            throw ScreenObservationError.windowROICropFailed(windowFrame)
        }

        let scaleX = CGFloat(fullCGImage.width) / screenWidthPts
        let scaleY = CGFloat(fullCGImage.height) / screenHeightPts

        // XCUIElement.frame coordinates are top-left screen points (Quartz display coordinates).
        // CGImage pixel coordinates also place (0, 0) at the top-left row/column.
        let visibleFrame = windowFrame.intersection(displayBounds)
        let cropPixelRect = CGRect(
            x: (visibleFrame.origin.x - displayBounds.origin.x) * scaleX,
            y: (visibleFrame.origin.y - displayBounds.origin.y) * scaleY,
            width: visibleFrame.size.width * scaleX,
            height: visibleFrame.size.height * scaleY
        ).integral

        guard cropPixelRect.width > 0, cropPixelRect.height > 0,
              let cropped = fullCGImage.cropping(to: cropPixelRect) else {
            throw ScreenObservationError.windowROICropFailed(cropPixelRect)
        }

        return cropped
    }

    /// Header visibility and screen observation capability probe.
    /// Verifies window ROI image extraction and Vision text recognition, and logs capture latency.
    /// Capture completion elapsed time represents a conservative capture roundtrip upper bound,
    /// not an exact hardware first-frame presentation timestamp.
    /// Full Row 63 acceptance (30-pane fixture preparation, card-grid structure verification,
    /// and live display compositor observation) remains catalogued as OPEN in docs/feature_registry.md.
    @MainActor
    func testScreenObservationCapabilityAndTiming() async throws {
        let t0 = CFAbsoluteTimeGetCurrent()
        let baselineScreenshot = XCUIScreen.main.screenshot()
        let baselineLatencyMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let baselineSize = baselineScreenshot.image.size
        print("[SCREEN_OBSERVATION] Baseline screenshot captured in \(String(format: "%.1f", baselineLatencyMs))ms, size=\(baselineSize)")
        XCTAssertGreaterThan(baselineSize.width, 0, "Baseline screen width should be non-zero")
        XCTAssertGreaterThan(baselineSize.height, 0, "Baseline screen height should be non-zero")
        XCTAssertGreaterThan(baselineScreenshot.pngRepresentation.count, 0, "Baseline PNG representation must be non-empty")

        let baselineAttachment = XCTAttachment(screenshot: baselineScreenshot)
        baselineAttachment.name = "Baseline-Prelaunch"
        baselineAttachment.lifetime = .keepAlways
        self.add(baselineAttachment)

        let app = try takoApplication()
        app.activate()
        let appWindow = app.windows.firstMatch
        XCTAssertTrue(appWindow.waitForExistence(timeout: 5), "Terminal window should appear")

        let preOpenScreenshot = XCUIScreen.main.screenshot()
        let preOpenAttachment = XCTAttachment(screenshot: preOpenScreenshot)
        preOpenAttachment.name = "PreOpen-NegativeControl"
        preOpenAttachment.lifetime = .keepAlways
        self.add(preOpenAttachment)

        // Vision failures throw; they cannot satisfy this negative control.
        let preOpenWindowCGImage = try cropToWindowROI(screenshot: preOpenScreenshot, window: appWindow)
        let preOpenTexts = try extractRecognizedText(from: preOpenWindowCGImage)
        let preOpenHasOverview = preOpenTexts.contains { $0.text.localizedCaseInsensitiveContains("Pane Overview") }
        XCTAssertFalse(preOpenHasOverview, "Pane Overview header text must be absent within the window ROI before open action")

        let tTrigger = CFAbsoluteTimeGetCurrent()
        app.typeKey("o", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.descendants(matching: .any)["PaneOverviewHeader"].waitForExistence(timeout: 2),
                      "Pane Overview must be visible before capturing its frame")

        // Capture-only latency excludes the UI driver's key injection and
        // one-second AX polling interval. Full Row 63 input-to-frame remains open.
        let captureStart = CFAbsoluteTimeGetCurrent()
        let overviewScreenshot = XCUIScreen.main.screenshot()
        let captureElapsedMs = (CFAbsoluteTimeGetCurrent() - captureStart) * 1000.0
        let triggerToCaptureMs = (CFAbsoluteTimeGetCurrent() - tTrigger) * 1000.0
        print("[SCREEN_OBSERVATION] Capture=\(captureElapsedMs) ms, trigger-to-capture including UI automation=\(triggerToCaptureMs) ms")

        let postTriggerAttachment = XCTAttachment(screenshot: overviewScreenshot)
        postTriggerAttachment.name = "PostTrigger-PaneOverview"
        postTriggerAttachment.lifetime = .keepAlways
        self.add(postTriggerAttachment)

        // 5. Expected-Content Recognition & Spatial Verification within Window ROI:
        // Use Apple Vision text recognition on window ROI to prove the rendered frame contains the expected "Pane Overview" header
        let postOpenWindowCGImage = try cropToWindowROI(screenshot: overviewScreenshot, window: appWindow)
        let postOpenTexts = try extractRecognizedText(from: postOpenWindowCGImage)
        let matchedOverview = postOpenTexts.first { $0.text.localizedCaseInsensitiveContains("Pane Overview") }
        XCTAssertNotNil(matchedOverview, "Expected content 'Pane Overview' must be recognized within the window ROI after open action")

        if let match = matchedOverview {
            print("[SCREEN_OBSERVATION] Recognized expected content in window ROI: '\(match.text)' at bounding box \(match.box)")
            // Verify spatial location: Vision bounding boxes have origin at bottom-left in normalized coordinates (0..1)
            // The overview header is located in the upper region of the window
            XCTAssertGreaterThan(match.box.origin.y, 0.5, "Recognized header must be located in upper window region")
        }

        // 6. Dismiss via Escape and verify recovery
        app.typeKey(.escape, modifierFlags: [])
        let overviewHeaderAX = app.descendants(matching: .any)["PaneOverviewHeader"]
        XCTAssertTrue(overviewHeaderAX.waitForNonExistence(timeout: 5), "Pane Overview should dismiss on Escape")
    }
}

