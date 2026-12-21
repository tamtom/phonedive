import Foundation
import UIKit

/// Zero-LLM, 0ms offline phone tools with full Arabic + English support (parity with Android `LocalTools.kt`).
enum LocalTools {
    static func arabicDigitsToLatin(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s {
            switch ch {
            case "٠"..."٩":
                let v = ch.unicodeScalars.first!.value - UnicodeScalar("٠").value
                out.append(Character(UnicodeScalar(48 + v)!))
            case "۰"..."۹":
                let v = ch.unicodeScalars.first!.value - UnicodeScalar("۰").value
                out.append(Character(UnicodeScalar(48 + v)!))
            case "×", "✕": out.append("*")
            case "÷": out.append("/")
            case "،": out.append(",")
            default: out.append(ch)
            }
        }
        return out
    }

    /// 0ms deterministic snapshot of iPhone battery, storage, local time/date, and active app for Live & turn-based tools.
    @MainActor
    static func deviceSummary(activeApp: String) -> String {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let pct = Int(round(max(0, UIDevice.current.batteryLevel) * 100))
        let charging = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
        let tf = DateFormatter()
        tf.locale = Locale(identifier: "en_US")
        tf.dateFormat = "h:mm a, EEEE d MMM yyyy"
        let nowStr = tf.string(from: Date())
        var storageStr = ""
        if let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
           let free = values.volumeAvailableCapacityForImportantUsage,
           let total = values.volumeTotalCapacity {
            storageStr = String(format: " | Storage: %.1f GB free / %.0f GB", Double(free) / 1e9, Double(total) / 1e9)
        }
        return "Time: \(nowStr) | Battery: \(pct)%\(charging ? " (charging)" : "")\(storageStr) | App: \(activeApp)"
    }

    @MainActor
    static func answer(_ raw: String) -> String? {
        let text = arabicDigitsToLatin(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        let ar = Words.hasArabic(raw)
        if let s = deviceStatus(text, ar: ar) { return s }
        if let w = worldTime(text, ar: ar) { return w }
        if let u = unitConvert(text) { return u }
        if let c = calculate(text) { return c }
        return nil
    }

    // MARK: - Device Status

    @MainActor
    private static func deviceStatus(_ text: String, ar: Bool) -> String? {
        let n = Words.norm(text)
        let batteryKeys: Set<String> = ["battery", "battery level", "how much battery", "how much battery is left", "البطاريه", "كم البطاريه", "قديش البطاريه", "شحن البطاريه"]
        if batteryKeys.contains(n) {
            UIDevice.current.isBatteryMonitoringEnabled = true
            let pct = Int(round(max(0, UIDevice.current.batteryLevel) * 100))
            let charging = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
            return ar ? "البطارية \(pct)%\(charging ? " (قيد الشحن)" : "")" : "Battery \(pct)%\(charging ? " (charging)" : "")"
        }

        let storageKeys: Set<String> = ["storage", "free storage", "how much storage is left", "المساحه", "التخزين", "كم ضايل مساحه", "قديش المساحه"]
        if storageKeys.contains(n) {
            if let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
               let free = values.volumeAvailableCapacityForImportantUsage,
               let total = values.volumeTotalCapacity {
                let freeGB = Double(free) / 1_000_000_000.0
                let totalGB = Double(total) / 1_000_000_000.0
                return ar
                    ? String(format: "المساحة المتاحة %.1f GB من %.0f GB", freeGB, totalGB)
                    : String(format: "%.1f GB free / %.0f GB", freeGB, totalGB)
            }
        }

        let timeKeys: Set<String> = ["what time is it", "time", "current time", "الساعه كم", "قديش الساعه", "كم الساعه"]
        if timeKeys.contains(n) {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US")
            f.dateFormat = "h:mm a"
            let t = f.string(from: Date())
            return ar ? "الساعة الآن \(t)" : t
        }

        let dateKeys: Set<String> = ["what day is it", "what is the date", "today s date", "اليوم شو", "كم التاريخ", "شو التاريخ اليوم"]
        if dateKeys.contains(n) {
            let f = DateFormatter()
            f.locale = Locale(identifier: ar ? "ar" : "en_US")
            f.dateFormat = "EEEE, d MMM yyyy"
            return f.string(from: Date())
        }
        return nil
    }

    // MARK: - World Clock

    private static let cities: [String: String] = [
        "amman": "Asia/Amman", "عمان": "Asia/Amman", "الاردن": "Asia/Amman",
        "dubai": "Asia/Dubai", "دبي": "Asia/Dubai", "الامارات": "Asia/Dubai",
        "riyadh": "Asia/Riyadh", "الرياض": "Asia/Riyadh", "السعوديه": "Asia/Riyadh",
        "cairo": "Africa/Cairo", "القاهره": "Africa/Cairo", "مصر": "Africa/Cairo",
        "doha": "Asia/Qatar", "الدوحه": "Asia/Qatar",
        "kuwait": "Asia/Kuwait", "الكويت": "Asia/Kuwait",
        "beirut": "Asia/Beirut", "بيروت": "Asia/Beirut",
        "istanbul": "Europe/Istanbul", "اسطنبول": "Europe/Istanbul",
        "london": "Europe/London", "لندن": "Europe/London",
        "paris": "Europe/Paris", "باريس": "Europe/Paris",
        "berlin": "Europe/Berlin", "برلين": "Europe/Berlin",
        "new york": "America/New_York", "نيويورك": "America/New_York",
        "san francisco": "America/Los_Angeles", "سان فرانسيسكو": "America/Los_Angeles",
        "los angeles": "America/Los_Angeles", "لوس انجلوس": "America/Los_Angeles",
        "tokyo": "Asia/Tokyo", "طوكيو": "Asia/Tokyo",
        "singapore": "Asia/Singapore", "سنغافوره": "Asia/Singapore",
        "sydney": "Australia/Sydney", "سيدني": "Australia/Sydney",
        "utc": "UTC", "gmt": "UTC"
    ]

    private static func worldTime(_ text: String, ar: Bool) -> String? {
        let norm = Words.norm(text)
        let prefixes = ["what s the time in ", "what is the time in ", "time in ", "كم الساعه في ", "قديش الساعه في ", "الساعه في ", "الوقت في "]
        guard let prefix = prefixes.first(where: { norm.hasPrefix($0) }) else { return nil }
        let city = String(norm.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        guard let tzID = cities[city], let tz = TimeZone(identifier: tzID) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.timeZone = tz
        f.dateFormat = "HH:mm (h:mm a), EEE d MMM"
        let s = f.string(from: Date())
        return ar ? "الوقت في \(city): \(s)" : "Time in \(city.capitalized): \(s)"
    }

    // MARK: - Unit Conversions

    private static let toMeters: [String: Double] = [
        "mm": 0.001, "cm": 0.01, "m": 1.0, "km": 1000.0,
        "in": 0.0254, "inch": 0.0254, "ft": 0.3048, "yd": 0.9144,
        "mi": 1609.344, "mile": 1609.344, "miles": 1609.344
    ]
    private static let toGrams: [String: Double] = [
        "mg": 0.001, "g": 1.0, "kg": 1000.0, "oz": 28.349523125, "lb": 453.59237, "lbs": 453.59237
    ]
    private static let toBytes: [String: Double] = [
        "b": 1.0, "kb": 1e3, "mb": 1e6, "gb": 1e9, "tb": 1e12,
        "kib": 1024.0, "mib": 1_048_576.0, "gib": 1_073_741_824.0
    ]
    private static let toMps: [String: Double] = [
        "mps": 1.0, "kmh": 1.0 / 3.6, "kph": 1.0 / 3.6, "mph": 0.44704
    ]

    private static let convRx = try! NSRegularExpression(
        pattern: #"^(?:convert\s+|حول\s+)?(-?\d+(?:\.\d+)?)\s*([a-zA-Z°]+)\s+(?:to|in|الى|ل)\s+([a-zA-Z°]+)$"#,
        options: .caseInsensitive
    )

    private static func formatNum(_ v: Double) -> String {
        let nf = NumberFormatter()
        nf.locale = Locale(identifier: "en_US")
        nf.numberStyle = .decimal
        nf.maximumFractionDigits = 4
        return nf.string(from: NSNumber(value: v)) ?? String(v)
    }

    private static func unitConvert(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let m = convRx.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let r1 = Range(m.range(at: 1), in: trimmed),
              let r2 = Range(m.range(at: 2), in: trimmed),
              let r3 = Range(m.range(at: 3), in: trimmed),
              let v = Double(trimmed[r1]) else { return nil }
        let u1 = trimmed[r2].lowercased().replacingOccurrences(of: "°", with: "")
        let u2 = trimmed[r3].lowercased().replacingOccurrences(of: "°", with: "")
        let result: Double?
        if ["c", "celsius"].contains(u1) && ["f", "fahrenheit"].contains(u2) {
            result = v * 9.0 / 5.0 + 32.0
        } else if ["f", "fahrenheit"].contains(u1) && ["c", "celsius"].contains(u2) {
            result = (v - 32.0) * 5.0 / 9.0
        } else if let a = toMeters[u1], let b = toMeters[u2] {
            result = v * a / b
        } else if let a = toGrams[u1], let b = toGrams[u2] {
            result = v * a / b
        } else if let a = toBytes[u1], let b = toBytes[u2] {
            result = v * a / b
        } else if let a = toMps[u1], let b = toMps[u2] {
            result = v * a / b
        } else {
            result = nil
        }
        return result.map { "\(formatNum(v)) \(u1) = \(formatNum($0)) \(u2)" }
    }

    // MARK: - Safe Recursive-Descent Calculator

    private static let pctRx = try! NSRegularExpression(
        pattern: #"^(?:what(?:'s| is)\s+|كم\s+)?(\d+(?:\.\d+)?)\s*%\s*(?:of|من)\s*(\d+(?:\.\d+)?)\??$"#,
        options: .caseInsensitive
    )

    static func calculate(_ raw: String) -> String? {
        let clean = arabicDigitsToLatin(raw).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "?؟")))
        if let m = pctRx.firstMatch(in: clean, range: NSRange(clean.startIndex..., in: clean)),
           let r1 = Range(m.range(at: 1), in: clean),
           let r2 = Range(m.range(at: 2), in: clean),
           let a = Double(clean[r1]), let b = Double(clean[r2]) {
            return "\(formatNum(a))% of \(formatNum(b)) = \(formatNum(a * b / 100.0))"
        }
        var expr = clean
        for p in ["what's ", "what is ", "calculate ", "calc ", "احسب ", "كم "] {
            if expr.lowercased().hasPrefix(p) {
                expr = String(expr.dropFirst(p.count))
                break
            }
        }
        expr = expr.replacingOccurrences(of: " ", with: "")
        guard expr.count >= 3, expr.contains(where: { "+-*/".contains($0) }) else { return nil }
        let allowed = CharacterSet(charactersIn: "0123456789.+-*/()")
        guard expr.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        var parser = MathParser(Array(expr))
        guard let value = try? parser.parse(), value.isFinite, abs(value) <= 1e15 else { return nil }
        return "= \(formatNum(value))"
    }

    private struct MathParser {
        let chars: [Character]
        var pos = 0

        init(_ chars: [Character]) { self.chars = chars }

        mutating func parse() throws -> Double {
            let v = try expr()
            guard pos == chars.count else { throw NSError(domain: "Math", code: 1) }
            return v
        }

        private mutating func expr() throws -> Double {
            var v = try term()
            while pos < chars.count && (chars[pos] == "+" || chars[pos] == "-") {
                let op = chars[pos]; pos += 1
                let r = try term()
                v = op == "+" ? v + r : v - r
            }
            return v
        }

        private mutating func term() throws -> Double {
            var v = try factor()
            while pos < chars.count && (chars[pos] == "*" || chars[pos] == "/") {
                let op = chars[pos]; pos += 1
                let r = try factor()
                if op == "/" && r == 0 { throw NSError(domain: "Math", code: 2) }
                v = op == "*" ? v * r : v / r
            }
            return v
        }

        private mutating func factor() throws -> Double {
            if pos < chars.count && chars[pos] == "-" { pos += 1; return -(try factor()) }
            if pos < chars.count && chars[pos] == "(" {
                pos += 1
                let v = try expr()
                guard pos < chars.count && chars[pos] == ")" else { throw NSError(domain: "Math", code: 3) }
                pos += 1
                return v
            }
            let start = pos
            while pos < chars.count && (chars[pos].isNumber || chars[pos] == ".") { pos += 1 }
            guard pos > start, let v = Double(String(chars[start..<pos])) else {
                throw NSError(domain: "Math", code: 4)
            }
            return v
        }
    }
}
