import Foundation
import UIKit

/// One-tap synthetic off-center keypad test for any OpenRouter model (adapted from Mobile Dive `RouterProbe`).
/// Sends a drawn 3×4 keypad image asking `"Tap the 6."` with the exact PhoneDive system prompt and
/// verifies vision, formatting (`tap X Y`), coordinate calibration (0–1000 vs raw pixels), and latency.
enum OpenRouterProbe {
    enum Outcome: Equatable, Sendable {
        case hit(seconds: Double)
        case wrongScalePixels(seconds: Double)
        case missed(String)
        case failed(String)
    }

    static func run(apiKey: String, model: String) async -> Outcome {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return .failed(L10n.t("probe.missing_key")) }
        guard !trimmedModel.isEmpty else { return .failed(L10n.t("probe.missing_model")) }

        guard let image = await MainActor.run(body: { Self.keypad().cgImage }),
              let photo = ScreenPatch.photo(image, tall: 1024, quality: 0.80) else {
            return .failed("Could not render test keypad image.")
        }

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        // Warm TLS/HTTP2 connection first so timing measures the model, not cold handshake.
        var warmReq = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/key")!, timeoutInterval: 10)
        warmReq.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        warmReq.networkServiceType = .responsiveData
        _ = try? await session.data(for: warmReq)

        func sendProbe(includeReasoning: Bool) async -> (Data, URLResponse, Double)? {
            var body: [String: Any] = [
                "model": trimmedModel,
                "stream": false,
                "max_tokens": 256,
                "temperature": 0.0,
                "provider": ["sort": "latency", "data_collection": "deny"],
                "messages": [
                    [
                        "role": "system",
                        "content": "You control an iPhone screen using a 0..1000 coordinate grid (0,0 top-left; 1000,1000 bottom-right). Reply with ONE command only: `tap X Y` at the exact center of the requested key. No explanation."
                    ],
                    [
                        "role": "user",
                        "content": [
                            ["type": "text", "text": "Tap the 6."],
                            ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(photo.data.base64EncodedString())"]]
                        ] as [[String: Any]]
                    ]
                ]
            ]
            if includeReasoning {
                body["reasoning"] = ["effort": "minimal", "exclude": true]
            }
            var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!, timeoutInterval: 30)
            request.httpMethod = "POST"
            request.networkServiceType = .responsiveData
            request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
            request.setValue("https://github.com/tamtom/phonedive", forHTTPHeaderField: "HTTP-Referer")
            request.setValue("PhoneDive", forHTTPHeaderField: "X-Title")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)

            let start = ContinuousClock.now
            guard let (data, response) = try? await session.data(for: request) else { return nil }
            let elapsed = (ContinuousClock.now - start) / .seconds(1)
            return (data, response, elapsed)
        }

        guard var result = await sendProbe(includeReasoning: true) else {
            return .failed(L10n.t("probe.timeout"))
        }
        var (data, response, elapsed) = result
        var status = (response as? HTTPURLResponse)?.statusCode ?? 0
        var json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if (status == 400 || status == 422),
           let errMsg = ((json?["error"] as? [String: Any])?["message"] as? String)?.lowercased(),
           errMsg.contains("reasoning"),
           let retry = await sendProbe(includeReasoning: false) {
            result = retry
            (data, response, elapsed) = result
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
            json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }

        guard status == 200, json?["error"] == nil else {
            if let msg = (json?["error"] as? [String: Any])?["message"] as? String, !msg.isEmpty {
                return .failed(String(msg.prefix(180)))
            }
            return .failed(L10n.f("planner.http", "OpenRouter", status == 200 ? 500 : status))
        }

        let choices = json?["choices"] as? [[String: Any]]
        let message = choices?.first?["message"] as? [String: Any]
        let content = (message?["content"] as? String) ?? ""

        switch OpenRouterProbeEvaluator.evaluate(replyText: content, imageWidth: photo.width, imageHeight: photo.height) {
        case .hit:
            return .hit(seconds: elapsed)
        case .wrongScalePixels:
            return .wrongScalePixels(seconds: elapsed)
        case .missed(let raw):
            return .missed(raw)
        }
    }

    @MainActor
    private static func keypad() -> UIImage {
        let size = CGSize(width: 603, height: 1311)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let labels = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"]
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            for row in 0..<4 {
                for col in 0..<3 {
                    let part = OpenRouterProbeEvaluator.spot(column: col, row: row)
                    let box = CGRect(
                        x: part.minX * size.width,
                        y: part.minY * size.height,
                        width: part.width * size.width,
                        height: part.height * size.height
                    )
                    UIColor(white: 0.90, alpha: 1).setFill()
                    UIBezierPath(roundedRect: box, cornerRadius: 28).fill()
                    let text = NSAttributedString(
                        string: labels[row * 3 + col],
                        attributes: [
                            .font: UIFont.systemFont(ofSize: 58, weight: .medium),
                            .foregroundColor: UIColor.black
                        ]
                    )
                    let bounds = text.size()
                    text.draw(at: CGPoint(x: box.midX - bounds.width / 2, y: box.midY - bounds.height / 2))
                }
            }
        }
    }
}
