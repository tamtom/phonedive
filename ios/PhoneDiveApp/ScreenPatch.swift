import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pure CPU screen-comparison utilities (adapted from PallavAg/mobile-dive `ScreenPatch`).
/// Never touches the GPU, so it works reliably while PhoneDive runs behind other apps on iOS 27.
public enum ScreenPatch {
    /// Mean absolute grayscale pixel delta (`0...255`) inside a `14% x 5%` box around normalized `(x, y)`.
    /// Used right before a tap to catch buttons that moved or disappeared while the model was thinking.
    public static func change(_ old: CGImage, _ new: CGImage, x: Double, y: Double) -> Double? {
        guard let a = patch(old, x, y), let b = patch(new, x, y), a.count == b.count, !a.isEmpty else {
            return nil
        }
        let sum = zip(a, b).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) }
        return sum / Double(a.count)
    }

    private static func patch(_ image: CGImage, _ x: Double, _ y: Double) -> [UInt8]? {
        let w = Double(image.width)
        let h = Double(image.height)
        guard w >= 16, h >= 16 else { return nil }
        let across = max(2.0, w * 0.14)
        let down = max(2.0, h * 0.05)
        let clampedX = min(max(0.0, x), 1.0)
        let clampedY = min(max(0.0, y), 1.0)
        let box = CGRect(
            x: min(max(0.0, clampedX * w - across / 2.0), max(0.0, w - across)),
            y: min(max(0.0, clampedY * h - down / 2.0), max(0.0, h - down)),
            width: min(across, w),
            height: min(down, h)
        ).integral
        guard box.width >= 1, box.height >= 1, let part = image.cropping(to: box) else { return nil }
        var values = [UInt8](repeating: 0, count: 16 * 12)
        let drawn = values.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(
                data: bytes.baseAddress,
                width: 16,
                height: 12,
                bitsPerComponent: 8,
                bytesPerRow: 16,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: 0
            ) else { return false }
            context.interpolationQuality = .low
            context.draw(part, in: CGRect(x: 0, y: 0, width: 16, height: 12))
            return true
        }
        return drawn ? values : nil
    }

    /// Downscales the screen below the top 7% status bar into a `48 x 96` grayscale outline.
    public static func outline(_ image: CGImage) -> [UInt8] {
        guard image.width >= 8, image.height >= 16 else { return [] }
        let top = image.height * 7 / 100
        let cropHeight = image.height - top
        guard cropHeight > 0,
              let part = image.cropping(to: CGRect(x: 0, y: top, width: image.width, height: cropHeight)) else {
            return []
        }
        var values = [UInt8](repeating: 0, count: 48 * 96)
        let drawn = values.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(
                data: bytes.baseAddress,
                width: 48,
                height: 96,
                bitsPerComponent: 8,
                bytesPerRow: 48,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: 0
            ) else { return false }
            context.interpolationQuality = .low
            context.draw(part, in: CGRect(x: 0, y: 0, width: 48, height: 96))
            return true
        }
        return drawn ? values : []
    }

    /// Returns `true` when at least 3 outline cells shifted by more than 10 luminance levels.
    /// Ignores blinking text cursors and status-bar pulsing dots while catching checkboxes, digits, and page loads.
    public static func differs(_ old: [UInt8], _ new: [UInt8]) -> Bool {
        guard old.count == new.count, !old.isEmpty else { return true }
        var cells = 0
        for (a, b) in zip(old, new) where abs(Int(a) - Int(b)) > 10 {
            cells += 1
            if cells >= 3 { return true }
        }
        return false
    }

    /// CPU-only JPEG encoder sized to `tall` pixels on the longest edge.
    public static func photo(_ image: CGImage, tall: Int = 1024, quality: Double = 0.75) -> (data: Data, width: Int, height: Int)? {
        guard image.width > 0, image.height > 0, tall > 0 else { return nil }
        let ratio = min(1.0, Double(tall) / Double(max(image.width, image.height)))
        let width = max(1, Int(Double(image.width) * ratio))
        let height = max(1, Int(Double(image.height) * ratio))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let small = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(target, small, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(target) ? (data as Data, width, height) : nil
    }

    /// iOS ignores the first ~10 points of a vertical drag gesture, causing picker wheels (timers/alarms)
    /// to stop one tick short unless compensated by ~1.15% of screen height along the travel direction.
    public static func verticalDragDeadzoneAdjustment(
        fromX: Double,
        fromY: Double,
        toX: Double,
        toY: Double
    ) -> Double {
        guard abs(toY - fromY) > abs(toX - fromX) else { return 0 }
        return toY > fromY ? 0.0115 : -0.0115
    }
}
