//
//  FrameDiffHash.swift
//  LocalBrainKit
//
//  Pure-Swift FNV-1a 32-bit hashing utility for fast screenshot and CGImage diffing.
//

import CoreGraphics
import Foundation

public enum FrameDiffHash {
    public static let fnvOffsetBasis: UInt32 = 0x811c9dc5
    public static let fnvPrime: UInt32 = 0x01000193

    public static func fnv1a32(_ data: Data) -> UInt32 {
        guard !data.isEmpty else { return fnvOffsetBasis }
        return data.withUnsafeBytes { rawBuffer in
            let typed = rawBuffer.bindMemory(to: UInt8.self)
            return fnv1a32(typed)
        }
    }

    public static func fnv1a32(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt32 {
        var hash = fnvOffsetBasis
        for byte in bytes {
            hash ^= UInt32(byte)
            hash = hash &* fnvPrime
        }
        return hash
    }

    public static func fnv1a32(image: CGImage) -> UInt32? {
        guard let provider = image.dataProvider,
              let cfData = provider.data else {
            return nil
        }
        let length = CFDataGetLength(cfData)
        guard length > 0 else { return fnvOffsetBasis }
        guard let bytePtr = CFDataGetBytePtr(cfData) else { return nil }
        return fnv1a32(UnsafeBufferPointer(start: bytePtr, count: length))
    }

    public static func hex(_ value: UInt32) -> String {
        String(format: "%08x", value)
    }
}
