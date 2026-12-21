import CoreGraphics
import Foundation
import UIKit
import Vision

struct ScreenElement: Sendable {
    let id: Int
    let label: String
    /// Normalized 0–1000 center coordinates (top-left origin, matching Android PhoneDive grid).
    let gridX: Int
    let gridY: Int
    let box: CGRect // Normalized 0..1 top-left origin
}

struct ScreenObservation: Sendable {
    let width: Int
    let height: Int
    let appHint: String
    let elements: [ScreenElement]
    let fingerprint: Int
    let imageBase64: String?
    let somAnnotated: Bool

    func element(_ id: Int) -> ScreenElement? {
        elements.first { $0.id == id }
    }

    func nearestElement(gridX: Int, gridY: Int, maxDist: Int = 75) -> ScreenElement? {
        elements.min(by: {
            hypot(Double($0.gridX - gridX), Double($0.gridY - gridY)) <
            hypot(Double($1.gridX - gridX), Double($1.gridY - gridY))
        }).flatMap { el in
            hypot(Double(el.gridX - gridX), Double(el.gridY - gridY)) <= Double(maxDist) ? el : nil
        }
    }

    func describe(limit: Int = 65) -> String {
        guard !elements.isEmpty else { return "(no readable text elements — rely on attached screenshot)" }
        return elements.prefix(limit).map { el in
            "#\(el.id) \"\(el.label)\" (\(el.gridX),\(el.gridY))"
        }.joined(separator: "\n")
    }

    static func diff(_ before: ScreenObservation, _ after: ScreenObservation) -> String {
        if before.fingerprint == after.fingerprint { return "no visible text change" }
        let oldSet = Set(before.elements.map(\.label))
        let newSet = Set(after.elements.map(\.label))
        let added = newSet.subtracting(oldSet).prefix(6)
        let removed = oldSet.subtracting(newSet).prefix(4)
        var parts: [String] = []
        if !added.isEmpty { parts.append("appeared: " + added.joined(separator: ", ")) }
        if !removed.isEmpty { parts.append("gone: " + removed.joined(separator: ", ")) }
        return parts.isEmpty ? "screen updated" : parts.joined(separator: " | ")
    }
}

/// On-device Apple Vision OCR (Arabic + English) + Set-of-Marks (#N) renderer + JPEG encoder.
enum VisionEngine {
    /// Fraction of viewport height at the top occupied by the Dynamic Island / status bar.
    /// Masked to solid black in encoded frames and dropped before numbering OCR elements
    /// so the agent never self-observes its own Live Activity text and IDs always start at #1.
    static let topMaskFraction: CGFloat = 0.062

    struct EncodedLiveFrame: Sendable {
        let base64: String
        let byteCount: Int
        let encodeMs: Int
    }

    static func analyze(
        cgImage: CGImage,
        appHint: String = "iPhone",
        includeImage: Bool = true,
        maxDim: CGFloat = 960,
        quality: CGFloat = 0.78,
        annotateSoM: Bool = true
    ) async -> ScreenObservation {
        await Task.detached(priority: .userInitiated) {
            let elements = recognizeElements(in: cgImage)
            var hasher = Hasher()
            hasher.combine(cgImage.width)
            hasher.combine(cgImage.height)
            for el in elements.prefix(40) {
                hasher.combine(el.label)
                hasher.combine(el.gridX / 20)
                hasher.combine(el.gridY / 20)
            }
            let fp = hasher.finalize()

            var base64: String?
            var didSoM = false
            if includeImage {
                let useSoM = annotateSoM && !elements.isEmpty
                if let jpeg = renderJPEG(cgImage: cgImage, maxDim: maxDim, quality: quality, elements: useSoM ? elements : []) {
                    base64 = jpeg.base64EncodedString()
                    didSoM = useSoM
                }
            }

            return ScreenObservation(
                width: cgImage.width,
                height: cgImage.height,
                appHint: appHint,
                elements: elements,
                fingerprint: fp,
                imageBase64: base64,
                somAnnotated: didSoM
            )
        }.value
    }

    /// Fast masked 768px Q75 JPEG for Gemini Live video stream (Google recommended 768px;
    /// empirically fastest encode + transport and strongest raw visual accuracy).
    static func encodeLiveFrame(cgImage: CGImage, maxDim: CGFloat = 768, quality: CGFloat = 0.75) -> EncodedLiveFrame? {
        let t0 = CFAbsoluteTimeGetCurrent()
        guard let data = renderJPEG(cgImage: cgImage, maxDim: maxDim, quality: quality, elements: []) else { return nil }
        let encodeMs = Int(round((CFAbsoluteTimeGetCurrent() - t0) * 1000.0))
        return EncodedLiveFrame(base64: data.base64EncodedString(), byteCount: data.count, encodeMs: encodeMs)
    }

    private static func recognizeElements(in cgImage: CGImage) -> [ScreenElement] {
        let fast = runOCR(in: cgImage, level: .fast, minHeight: 0.005)
        // Sparse / keypad screens (e.g. Calculator single digits, PIN pads) are often missed by .fast OCR;
        // fall back to .accurate only when .fast finds fewer than 8 labels.
        let observations: [VNRecognizedTextObservation]
        if fast.count < 8 {
            let accurate = runOCR(in: cgImage, level: .accurate, minHeight: 0.008)
            observations = accurate.count > fast.count ? accurate : fast
        } else {
            observations = fast
        }
        // Convert Vision bottom-left coords to top-left normalized coords, sort top-to-bottom then left-to-right.
        let raw: [(String, CGRect)] = observations.compactMap { obs in
            guard let text = obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return nil }
            let bb = obs.boundingBox
            let topLeft = CGRect(x: bb.minX, y: 1.0 - bb.maxY, width: bb.width, height: bb.height)
            // Drop status bar & Dynamic Island BEFORE numbering so element IDs always start at #1.
            if topLeft.midY < topMaskFraction { return nil }
            return (String(text.prefix(80)), topLeft)
        }.sorted { a, b in
            if abs(a.1.midY - b.1.midY) > 0.02 { return a.1.midY < b.1.midY }
            return a.1.midX < b.1.midX
        }

        return raw.prefix(80).enumerated().map { idx, item in
            ScreenElement(
                id: idx + 1,
                label: item.0,
                gridX: Int(round(item.1.midX * 1000.0)).clamped(to: 0...1000),
                gridY: Int(round(item.1.midY * 1000.0)).clamped(to: 0...1000),
                box: item.1
            )
        }
    }

    private static func runOCR(in cgImage: CGImage, level: VNRequestTextRecognitionLevel, minHeight: Float) -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US", "ar-SA"]
        request.minimumTextHeight = minHeight

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            return request.results ?? []
        } catch {
            return []
        }
    }

    private static func renderJPEG(cgImage: CGImage, maxDim: CGFloat, quality: CGFloat, elements: [ScreenElement]) -> Data? {
        let origW = CGFloat(cgImage.width)
        let origH = CGFloat(cgImage.height)
        guard origW > 0, origH > 0 else { return nil }
        let scale = min(1.0, maxDim / max(origW, origH))
        let w = max(1, Int(round(origW * scale)))
        let h = max(1, Int(round(origH * scale)))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format)
        let img = renderer.image { ctx in
            UIImage(cgImage: cgImage).draw(in: CGRect(x: 0, y: 0, width: w, height: h))
            let g = ctx.cgContext
            // Mask top Dynamic Island / status bar strip to black while preserving exact 0-1000 coordinate geometry.
            let maskH = max(1, Int(round(CGFloat(h) * topMaskFraction)))
            g.setFillColor(UIColor.black.cgColor)
            g.fill(CGRect(x: 0, y: 0, width: w, height: maskH))
            guard !elements.isEmpty else { return }
            let font = UIFont.boldSystemFont(ofSize: max(11, CGFloat(w) * 0.024))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: UIColor.white
            ]
            for el in elements.prefix(55) {
                let rect = CGRect(
                    x: el.box.minX * CGFloat(w),
                    y: el.box.minY * CGFloat(h),
                    width: el.box.width * CGFloat(w),
                    height: el.box.height * CGFloat(h)
                )
                g.setStrokeColor(UIColor.systemCyan.withAlphaComponent(0.75).cgColor)
                g.setLineWidth(1.5)
                g.stroke(rect)

                let tag = "#\(el.id)" as NSString
                let size = tag.size(withAttributes: attrs)
                let pill = CGRect(
                    x: max(2, min(CGFloat(w) - size.width - 8, rect.minX)),
                    y: max(2, rect.minY - size.height - 2),
                    width: size.width + 6,
                    height: size.height + 2
                )
                g.setFillColor(UIColor(red: 0.05, green: 0.09, blue: 0.16, alpha: 0.88).cgColor)
                UIBezierPath(roundedRect: pill, cornerRadius: 4).fill()
                tag.draw(at: CGPoint(x: pill.minX + 3, y: pill.minY + 1), withAttributes: attrs)
            }
        }
        return img.jpegData(compressionQuality: quality)
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
