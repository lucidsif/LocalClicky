//
//  CropZoomGeometry.swift
//  LocalBrainKit
//
//  Pure two-stage coarse-to-fine crop-zoom geometry for high-DPI / Retina
//  pointing and grounding refinement. Aligns crop dimensions to the vision
//  encoder's patch stride (32px default for Holo / Qwen3.5 / ViT), clamps
//  strictly inside the full screenshot bounds, and remaps crop coordinates
//  back to both full-image pixels and normalized 0...1000 space.
//

import CoreGraphics
import Foundation

/// Describes one cropped zoom window within a full screenshot.
public struct CropZoomSpec: Equatable, Sendable {
    public let cropRect: CGRect
    public let fullSize: CGSize

    public init(cropRect: CGRect, fullSize: CGSize) {
        self.cropRect = cropRect
        self.fullSize = fullSize
    }
}

/// Pure geometry helpers for coarse-to-fine grounding crop computation and coordinate remapping.
public enum CropZoomGeometry {
    /// Computes a clamped, patch-stride-aligned crop rectangle in full-image pixel space
    /// centered around `normalizedPoint` (in `0...1000` normalized image coordinates).
    public static func computeCropRect(
        around normalizedPoint: CGPoint,
        imageSize: CGSize,
        fraction: CGFloat = 0.30,
        patchStride: CGFloat = 32,
        minSide: CGFloat = 256
    ) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }

        let safeFraction = min(max(fraction, 0.05), 1.0)
        let nx = min(max(normalizedPoint.x, 0), 1000)
        let ny = min(max(normalizedPoint.y, 0), 1000)

        let centerX = (nx / 1000.0) * imageSize.width
        let centerY = (ny / 1000.0) * imageSize.height

        let cropWidth = alignedDimension(
            desired: max(minSide, imageSize.width * safeFraction),
            maxDimension: imageSize.width,
            patchStride: patchStride
        )
        let cropHeight = alignedDimension(
            desired: max(minSide, imageSize.height * safeFraction),
            maxDimension: imageSize.height,
            patchStride: patchStride
        )

        let rawOriginX = (centerX - cropWidth / 2.0).rounded()
        let rawOriginY = (centerY - cropHeight / 2.0).rounded()

        let originX = max(0, min(rawOriginX, imageSize.width - cropWidth))
        let originY = max(0, min(rawOriginY, imageSize.height - cropHeight))

        return CGRect(x: originX, y: originY, width: cropWidth, height: cropHeight)
    }

    /// Remaps a normalized `0...1000` point predicted on the cropped image back into
    /// full-image pixel coordinates and full-image normalized `0...1000` coordinates.
    public static func remapPoint(
        cropNormalizedPoint: CGPoint,
        cropRect: CGRect,
        fullImageSize: CGSize
    ) -> (pixelPoint: CGPoint, normalizedPoint: CGPoint) {
        let nx = min(max(cropNormalizedPoint.x, 0), 1000)
        let ny = min(max(cropNormalizedPoint.y, 0), 1000)
        let cropPixel = CGPoint(
            x: (nx / 1000.0) * cropRect.width,
            y: (ny / 1000.0) * cropRect.height
        )
        return remapPixelPoint(
            cropPixelPoint: cropPixel,
            cropRect: cropRect,
            fullImageSize: fullImageSize
        )
    }

    /// Remaps a pixel point inside the cropped image back into full-image pixel
    /// coordinates and full-image normalized `0...1000` coordinates.
    public static func remapPixelPoint(
        cropPixelPoint: CGPoint,
        cropRect: CGRect,
        fullImageSize: CGSize
    ) -> (pixelPoint: CGPoint, normalizedPoint: CGPoint) {
        guard fullImageSize.width > 0, fullImageSize.height > 0 else {
            return (.zero, .zero)
        }
        let clampedCropX = min(max(cropPixelPoint.x, 0), cropRect.width)
        let clampedCropY = min(max(cropPixelPoint.y, 0), cropRect.height)

        let fullX = min(max(cropRect.origin.x + clampedCropX, 0), fullImageSize.width)
        let fullY = min(max(cropRect.origin.y + clampedCropY, 0), fullImageSize.height)

        let normX = (fullX / fullImageSize.width) * 1000.0
        let normY = (fullY / fullImageSize.height) * 1000.0

        return (
            pixelPoint: CGPoint(x: fullX, y: fullY),
            normalizedPoint: CGPoint(x: normX, y: normY)
        )
    }

    // MARK: - Private helpers

    private static func alignedDimension(
        desired: CGFloat,
        maxDimension: CGFloat,
        patchStride: CGFloat
    ) -> CGFloat {
        let clamped = min(max(1, desired), maxDimension)
        guard patchStride > 1 else { return clamped.rounded() }
        let maxAligned = floor(maxDimension / patchStride) * patchStride
        guard maxAligned >= patchStride else { return maxDimension }
        let rounded = max(patchStride, (clamped / patchStride).rounded() * patchStride)
        return min(rounded, maxAligned)
    }
}
