//
//  CompanionScreenCaptureUtility.swift
//  leanring-buddy
//
//  Standalone screenshot capture for the companion voice flow.
//  Decoupled from the legacy ScreenshotManager so the companion mode
//  can capture screenshots independently without session state.
//

import AppKit
import ImageIO
import LocalBrainKit
import ScreenCaptureKit
import UniformTypeIdentifiers

struct CompanionScreenCapture: Sendable {
    let imageData: Data
    let label: String
    let isCursorScreen: Bool
    let displayWidthInPoints: Int
    let displayHeightInPoints: Int
    let displayFrame: CGRect
    let screenshotWidthInPixels: Int
    let screenshotHeightInPixels: Int
}

@MainActor
enum CompanionScreenCaptureUtility {

    /// Captures only the display under the cursor as a native-resolution `CGImage`
    /// plus its AppKit point size, excluding LocalClicky's own windows. Used by
    /// zero-LLM clipboard screenshot commands to avoid a lossy JPEG round-trip.
    static func captureCursorScreenCGImage() async throws -> (cgImage: CGImage, pointSize: NSSize) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard !content.displays.isEmpty else {
            throw NSError(domain: "CompanionScreenCapture", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "No display available for capture"])
        }

        let mouseLocation = NSEvent.mouseLocation
        let ownBundleIdentifier = Bundle.main.bundleIdentifier
        let ownAppWindows = content.windows.filter { window in
            window.owningApplication?.bundleIdentifier == ownBundleIdentifier
        }

        var nsScreenByDisplayID: [CGDirectDisplayID: NSScreen] = [:]
        for screen in NSScreen.screens {
            if let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID {
                nsScreenByDisplayID[screenNumber] = screen
            }
        }

        let display = content.displays.first { candidate in
            let frame = nsScreenByDisplayID[candidate.displayID]?.frame ?? candidate.frame
            return frame.contains(mouseLocation)
        } ?? content.displays[0]

        let displayFrame = nsScreenByDisplayID[display.displayID]?.frame
            ?? CGRect(x: display.frame.origin.x, y: display.frame.origin.y,
                      width: CGFloat(display.width), height: CGFloat(display.height))
        let scaleFactor = nsScreenByDisplayID[display.displayID]?.backingScaleFactor ?? 1.0

        let filter = SCContentFilter(display: display, excludingWindows: ownAppWindows)
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((CGFloat(display.width) * scaleFactor).rounded()))
        configuration.height = max(1, Int((CGFloat(display.height) * scaleFactor).rounded()))

        let image = try await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: configuration
        )
        return (image, NSSize(width: displayFrame.width, height: displayFrame.height))
    }

    /// Captures only the display under the cursor. The response pipeline sends a
    /// single image to the vision model, so avoiding secondary-display captures
    /// removes unnecessary ScreenCaptureKit and JPEG work on multi-monitor Macs.
    static func captureCursorScreenAsJPEG(maxLongEdge: Int? = nil) async throws -> CompanionScreenCapture {
        let captures = try await captureScreensAsJPEG(cursorScreenOnly: true, maxLongEdge: maxLongEdge)
        guard let cursorCapture = captures.first(where: { $0.isCursorScreen }) ?? captures.first else {
            throw NSError(domain: "CompanionScreenCapture", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: "Failed to capture the cursor screen"])
        }
        return cursorCapture
    }

    /// Captures only the display that holds `point` (global AppKit coordinates), for a drive step that
    /// looks at the front app's window wherever the cursor is. The capture's `isCursorScreen` is true
    /// for that display. The app's own windows are left out, as for every capture here.
    static func captureDisplayAsJPEG(containing point: CGPoint, maxLongEdge: Int? = nil) async throws -> CompanionScreenCapture {
        let captures = try await captureScreensAsJPEG(cursorScreenOnly: true, focusPoint: point, maxLongEdge: maxLongEdge)
        guard let capture = captures.first else {
            throw NSError(domain: "CompanionScreenCapture", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: "Failed to capture the display"])
        }
        return capture
    }

    /// Captures all connected displays as JPEG data, labeling each with
    /// whether the user's cursor is on that screen. This gives the AI
    /// full context across multiple monitors.
    static func captureAllScreensAsJPEG(maxLongEdge: Int? = nil) async throws -> [CompanionScreenCapture] {
        try await captureScreensAsJPEG(cursorScreenOnly: false, maxLongEdge: maxLongEdge)
    }

    /// Downscales an already-captured `CompanionScreenCapture` if `maxLongEdge > 0`
    /// and its pixel dimensions exceed `maxLongEdge`, updating pixel dimensions to
    /// match the encoded JPEG while preserving `displayFrame` and point dimensions.
    nonisolated static func capped(_ capture: CompanionScreenCapture, maxLongEdge: Int) -> CompanionScreenCapture {
        guard maxLongEdge > 0,
              max(capture.screenshotWidthInPixels, capture.screenshotHeightInPixels) > maxLongEdge,
              let source = CGImageSourceCreateWithData(capture.imageData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return capture
        }
        let downscaled = downscaleCGImage(cgImage, maxLongEdge: maxLongEdge)
        guard let jpegData = encodeJPEG(downscaled, compressionQuality: 0.8) else {
            return capture
        }
        return CompanionScreenCapture(
            imageData: jpegData,
            label: capture.label,
            isCursorScreen: capture.isCursorScreen,
            displayWidthInPoints: capture.displayWidthInPoints,
            displayHeightInPoints: capture.displayHeightInPoints,
            displayFrame: capture.displayFrame,
            screenshotWidthInPixels: downscaled.width,
            screenshotHeightInPixels: downscaled.height
        )
    }

    nonisolated static func downscaleCGImage(_ image: CGImage, maxLongEdge: Int) -> CGImage {
        guard maxLongEdge > 0 else { return image }
        let width = image.width
        let height = image.height
        let longEdge = max(width, height)
        guard longEdge > maxLongEdge, width > 0, height > 0 else { return image }

        let scale = CGFloat(maxLongEdge) / CGFloat(longEdge)
        let targetWidth = max(1, Int((CGFloat(width) * scale).rounded()))
        let targetHeight = max(1, Int((CGFloat(height) * scale).rounded()))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        guard let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return context.makeImage() ?? image
    }

    nonisolated static func encodeJPEG(_ image: CGImage, compressionQuality: CGFloat = 0.8) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let options = [kCGImageDestinationLossyCompressionQuality: compressionQuality] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return data as Data
    }

    struct CroppedZoomImage: Sendable {
        let jpegData: Data
        let fullImageSize: CGSize
        let cropRect: CGRect
        let cropWidthInPixels: Int
        let cropHeightInPixels: Int
    }

    /// Crops a zoomed region around `normalizedPoint` (0...1000) using `CropZoomGeometry`
    /// when the source JPEG is large enough (`max(w, h) >= minLongEdge`).
    nonisolated static func makeCropZoomJPEG(
        from jpegData: Data,
        aroundNormalizedPoint normalizedPoint: CGPoint,
        minLongEdge: Int = 640,
        compressionQuality: CGFloat = 0.85
    ) -> CroppedZoomImage? {
        guard !jpegData.isEmpty,
              let source = CGImageSourceCreateWithData(jpegData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let width = cgImage.width
        let height = cgImage.height
        guard max(width, height) >= minLongEdge, width > 0, height > 0 else {
            return nil
        }
        let fullSize = CGSize(width: width, height: height)
        let rawCropRect = CropZoomGeometry.computeCropRect(around: normalizedPoint, imageSize: fullSize)
        let integralRect = rawCropRect.integral.intersection(CGRect(origin: .zero, size: fullSize))
        guard integralRect.width >= 32,
              integralRect.height >= 32,
              let cropped = cgImage.cropping(to: integralRect),
              let croppedJPEG = encodeJPEG(cropped, compressionQuality: compressionQuality) else {
            return nil
        }
        return CroppedZoomImage(
            jpegData: croppedJPEG,
            fullImageSize: fullSize,
            cropRect: integralRect,
            cropWidthInPixels: cropped.width,
            cropHeightInPixels: cropped.height
        )
    }

    private static func captureScreensAsJPEG(
        cursorScreenOnly: Bool,
        focusPoint: CGPoint? = nil,
        maxLongEdge: Int? = nil
    ) async throws -> [CompanionScreenCapture] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)

        guard !content.displays.isEmpty else {
            throw NSError(domain: "CompanionScreenCapture", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "No display available for capture"])
        }

        let mouseLocation = focusPoint ?? NSEvent.mouseLocation

        // Exclude all windows belonging to this app AND built-in password managers / vaults
        // (`LocalPrivacyShield`) so neither our overlays nor sensitive credential windows
        // ever appear in captured screenshots.
        let ownBundleIdentifier = Bundle.main.bundleIdentifier
        let excludedWindows = content.windows.filter { window in
            let bundleID = window.owningApplication?.bundleIdentifier
            let appName = window.owningApplication?.applicationName
            return bundleID == ownBundleIdentifier
                || LocalPrivacyShield.isPrivacyExcludedApp(bundleID: bundleID, appName: appName)
        }

        // Build a lookup from display ID to NSScreen so we can use AppKit-coordinate
        // frames instead of CG-coordinate frames. NSEvent.mouseLocation and NSScreen.frame
        // both use AppKit coordinates (bottom-left origin), while SCDisplay.frame uses
        // Core Graphics coordinates (top-left origin). On multi-display setups, the Y
        // origins differ for secondary displays, which breaks cursor-contains checks
        // and downstream coordinate conversions.
        var nsScreenByDisplayID: [CGDirectDisplayID: NSScreen] = [:]
        for screen in NSScreen.screens {
            if let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID {
                nsScreenByDisplayID[screenNumber] = screen
            }
        }

        // Sort displays so the cursor screen is always first
        let sortedDisplays = content.displays.sorted { displayA, displayB in
            let frameA = nsScreenByDisplayID[displayA.displayID]?.frame ?? displayA.frame
            let frameB = nsScreenByDisplayID[displayB.displayID]?.frame ?? displayB.frame
            let aContainsCursor = frameA.contains(mouseLocation)
            let bContainsCursor = frameB.contains(mouseLocation)
            if aContainsCursor != bContainsCursor { return aContainsCursor }
            return false
        }

        var capturedScreens: [CompanionScreenCapture] = []

        let displaysToCapture = cursorScreenOnly ? Array(sortedDisplays.prefix(1)) : sortedDisplays

        for (displayIndex, display) in displaysToCapture.enumerated() {
            // Use NSScreen.frame (AppKit coordinates, bottom-left origin) so
            // displayFrame is in the same coordinate system as NSEvent.mouseLocation
            // and the overlay window's screenFrame in BlueCursorView.
            let displayFrame = nsScreenByDisplayID[display.displayID]?.frame
                ?? CGRect(x: display.frame.origin.x, y: display.frame.origin.y,
                          width: CGFloat(display.width), height: CGFloat(display.height))
            let isCursorScreen = displayFrame.contains(mouseLocation)

            let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)

            let configuration = SCStreamConfiguration()
            let scaleFactor = nsScreenByDisplayID[display.displayID]?.backingScaleFactor ?? 1.0
            let nativeLongEdge = max(Int(CGFloat(display.width) * scaleFactor),
                                     Int(CGFloat(display.height) * scaleFactor))
            let targetLongEdge: Int = {
                guard let maxLongEdge else { return 1152 }
                if maxLongEdge == 0 { return max(1, nativeLongEdge) }
                return min(max(1, nativeLongEdge), maxLongEdge)
            }()

            let aspectRatio = CGFloat(display.width) / CGFloat(display.height)
            if display.width >= display.height {
                configuration.width = targetLongEdge
                configuration.height = max(1, Int((CGFloat(targetLongEdge) / aspectRatio).rounded()))
            } else {
                configuration.height = targetLongEdge
                configuration.width = max(1, Int((CGFloat(targetLongEdge) * aspectRatio).rounded()))
            }

            let rawImage = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: configuration
            )
            let encoded = await Task.detached(priority: .userInitiated) { () -> (data: Data, width: Int, height: Int)? in
                let cgImage: CGImage
                if let maxLongEdge, maxLongEdge > 0 {
                    cgImage = CompanionScreenCaptureUtility.downscaleCGImage(rawImage, maxLongEdge: maxLongEdge)
                } else {
                    cgImage = rawImage
                }
                guard let jpegData = CompanionScreenCaptureUtility.encodeJPEG(cgImage, compressionQuality: 0.8) else {
                    return nil
                }
                return (jpegData, cgImage.width, cgImage.height)
            }.value

            guard let encoded else {
                continue
            }

            let screenLabel: String
            if sortedDisplays.count == 1 {
                screenLabel = "user's screen (cursor is here)"
            } else if isCursorScreen {
                screenLabel = "screen \(displayIndex + 1) of \(sortedDisplays.count) — cursor is on this screen (primary focus)"
            } else {
                screenLabel = "screen \(displayIndex + 1) of \(sortedDisplays.count) — secondary screen"
            }

            capturedScreens.append(CompanionScreenCapture(
                imageData: encoded.data,
                label: screenLabel,
                isCursorScreen: isCursorScreen,
                displayWidthInPoints: Int(displayFrame.width),
                displayHeightInPoints: Int(displayFrame.height),
                displayFrame: displayFrame,
                screenshotWidthInPixels: encoded.width,
                screenshotHeightInPixels: encoded.height
            ))
        }

        guard !capturedScreens.isEmpty else {
            throw NSError(domain: "CompanionScreenCapture", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: "Failed to capture any screen"])
        }

        return capturedScreens
    }
}
