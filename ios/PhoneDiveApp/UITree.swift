import CoreGraphics
import Foundation

/// Where a `ScreenElement` came from: native iOS Accessibility UI Tree (`remoteAXService`)
/// or on-device Apple Vision OCR fallback / gap-fill.
public enum ScreenElementSource: String, Sendable, Equatable {
    case axTree
    case ocr
}

/// One visible, addressable element on the iPhone screen, normalized to the 0–1000 PhoneDive grid.
public struct ScreenElement: Sendable, Equatable {
    public let id: Int
    public let label: String
    /// Normalized 0–1000 center coordinates (top-left origin, matching Android PhoneDive grid).
    public let gridX: Int
    public let gridY: Int
    /// Normalized 0..1 bounding box (top-left origin).
    public let box: CGRect
    public let role: String
    public let value: String
    public let hint: String
    public let identifier: String
    public let clickable: Bool
    public let editable: Bool
    public let enabled: Bool
    public let selected: Bool
    public let focused: Bool
    public let flags: [String]
    public let source: ScreenElementSource

    public init(
        id: Int,
        label: String,
        gridX: Int,
        gridY: Int,
        box: CGRect,
        role: String = "text",
        value: String = "",
        hint: String = "",
        identifier: String = "",
        clickable: Bool = false,
        editable: Bool = false,
        enabled: Bool = true,
        selected: Bool = false,
        focused: Bool = false,
        flags: [String] = [],
        source: ScreenElementSource = .ocr
    ) {
        self.id = id
        self.label = label
        self.gridX = gridX
        self.gridY = gridY
        self.box = box
        self.role = role
        self.value = value
        self.hint = hint
        self.identifier = identifier
        self.clickable = clickable
        self.editable = editable
        self.enabled = enabled
        self.selected = selected
        self.focused = focused
        self.flags = flags
        self.source = source
    }

    func matches(_ label: String) -> Bool {
        let query = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return !query.isEmpty && self.label.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(query) == .orderedSame
    }

    public var isInteractive: Bool {
        clickable || editable || [
            "button", "switch", "search_field", "text_field", "secure_text_field",
            "tab", "link", "key", "adjustable"
        ].contains(role)
    }
}

/// One full observation of the iPhone screen: semantic UI tree (and/or OCR elements),
/// optional 960px Set-of-Marks JPEG, monotonic revision, visual hash, and change fingerprint.
public struct ScreenObservation: Sendable {
    public let width: Int
    public let height: Int
    public let appHint: String
    public let elements: [ScreenElement]
    public let fingerprint: Int
    public let imageBase64: String?
    public let somAnnotated: Bool
    public let hasNativeUITree: Bool
    public let keyboard: Bool
    public let screenRevision: Int
    public let visualHash: UInt64

    public init(
        width: Int,
        height: Int,
        appHint: String,
        elements: [ScreenElement],
        fingerprint: Int,
        imageBase64: String?,
        somAnnotated: Bool,
        hasNativeUITree: Bool = false,
        keyboard: Bool = false,
        screenRevision: Int = 0,
        visualHash: UInt64 = 0
    ) {
        self.width = width
        self.height = height
        self.appHint = appHint
        self.elements = elements
        self.fingerprint = fingerprint
        self.imageBase64 = imageBase64
        self.somAnnotated = somAnnotated
        self.hasNativeUITree = hasNativeUITree
        self.keyboard = keyboard
        self.screenRevision = screenRevision
        self.visualHash = visualHash
    }

    public func element(_ id: Int) -> ScreenElement? {
        elements.first { $0.id == id }
    }

    // Tap labels are identifiers, not search terms. Preserve punctuation and operator keys.
    func uniqueTarget(_ label: String) -> ScreenElement? {
        let matches = elements.filter { $0.enabled && $0.matches(label) }
        let controls = matches.filter(\.isInteractive)
        let pool = controls.isEmpty ? matches : controls
        return pool.count == 1 ? pool.first : nil
    }

    func target(_ cmd: Cmd) -> ScreenElement? {
        if let id = cmd.ref {
            guard let el = element(id), el.enabled,
                  cmd.text.map({ el.matches($0) }) ?? true else { return nil }
            return el
        }
        guard cmd.nums.isEmpty, let label = cmd.text else { return nil }
        return uniqueTarget(label)
    }

    func sameTarget(_ id: Int, as old: ScreenObservation) -> Bool {
        guard appHint == old.appHint, width == old.width, height == old.height,
              let a = old.element(id), let b = element(id), b.enabled,
              a.role == b.role, a.source == b.source, a.identifier == b.identifier,
              a.label == b.label, a.value == b.value, a.box == b.box else { return false }
        return a.gridX == b.gridX && a.gridY == b.gridY
    }

    // Only native Calculator keys can bypass a full animation settle. Recheck the
    // foreground app and the entire keypad on a fresh tree between each pair.
    func calculatorKey(_ cmd: Cmd) -> ScreenElement? {
        guard hasNativeUITree, !keyboard,
              ["calculator", "com.apple.calculator", "الحاسبة"].contains(appHint.lowercased()),
              cmd.verb == "tap", let key = target(cmd), key.source == .axTree, key.isInteractive,
              ["0","1","2","3","4","5","6","7","8","9","+","−","-","×","÷","=",".","plus","minus","equals","multiply","divide"].contains(key.label.lowercased())
        else { return nil }
        return key
    }

    func allowsKeyPair(_ first: Cmd, _ next: Cmd, fresh: ScreenObservation) -> Bool {
        guard calculatorKey(first) != nil, let key = calculatorKey(next),
              fresh.calculatorKey(next)?.id == key.id else { return false }
        let controls = elements.filter { $0.source == .axTree && $0.isInteractive }
        return controls.count >= 10 &&
            controls.count == fresh.elements.filter { $0.source == .axTree && $0.isInteractive }.count &&
            controls.allSatisfy { fresh.sameTarget($0.id, as: self) }
    }

    public func nearestElement(gridX: Int, gridY: Int, maxDist: Int = 75) -> ScreenElement? {
        elements.min(by: {
            hypot(Double($0.gridX - gridX), Double($0.gridY - gridY)) <
            hypot(Double($1.gridX - gridX), Double($1.gridY - gridY))
        }).flatMap { el in
            hypot(Double(el.gridX - gridX), Double(el.gridY - gridY)) <= Double(maxDist) ? el : nil
        }
    }

    public static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Structured element table formatted to match Android PhoneDive's rich UI-tree schema
    /// when native iOS Accessibility UI Tree is available, or compact OCR table on fallback.
    public func describe(limit: Int = 90) -> String {
        guard !elements.isEmpty else {
            return "(no readable elements — rely on attached screenshot)"
        }
        let chosen = UITreePrioritizer.select(elements, budget: limit)
        if !hasNativeUITree {
            return chosen.map { el in
                "#\(el.id) \(Self.quote(el.label)) (\(el.gridX),\(el.gridY))"
            }.joined(separator: "\n")
        }
        return chosen.map { el in
            var line = "#\(el.id) \(el.role)"
            if !el.label.isEmpty {
                line += " \(Self.quote(el.label))"
            }
            if !el.value.isEmpty {
                line += " = \(Self.quote(el.value))"
            }
            line += " (\(el.gridX),\(el.gridY))"
            for flag in el.flags {
                line += " [\(flag)]"
            }
            if el.source == .ocr {
                line += " [ocr]"
            }
            return line
        }.joined(separator: "\n")
    }

    /// Compact structured diff telling the model exactly what changed after an action.
    public static func diff(_ before: ScreenObservation, _ after: ScreenObservation) -> String {
        if before.appHint != after.appHint && !after.appHint.isEmpty && after.appHint != "iPhone" {
            return "app -> \(after.appHint) (\(after.elements.count) items)"
        }
        var notes: [String] = []
        if before.keyboard != after.keyboard {
            notes.append(after.keyboard ? "keyboard opened" : "keyboard closed")
        }
        if before.fingerprint == after.fingerprint && notes.isEmpty {
            return before.hasNativeUITree || after.hasNativeUITree ? "no UI tree change" : "no visible text change"
        }

        if before.hasNativeUITree && after.hasNativeUITree {
            let oldSig = Set(before.elements.map { "\($0.role):\($0.label):\($0.value):\($0.flags.joined(separator: ","))" })
            let added = after.elements.filter { !oldSig.contains("\($0.role):\($0.label):\($0.value):\($0.flags.joined(separator: ","))") }
            if let sel = added.first(where: { $0.selected && !$0.label.isEmpty }) {
                notes.append("selected \"\(sel.label.prefix(30))\"")
            }
            if let field = added.first(where: { $0.editable && ($0.focused || !$0.value.isEmpty) }) {
                let name = field.label.isEmpty ? "input" : String(field.label.prefix(24))
                notes.append("field \"\(name)\"=\(quote(String(field.value.prefix(30))))")
            }
            if let sw = added.first(where: { $0.role == "switch" && !$0.label.isEmpty }) {
                notes.append("switch \"\(sw.label.prefix(24))\"=\(quote(sw.value))")
            }
            let newTexts = added.filter { !$0.label.isEmpty }.map { String($0.label.prefix(28)) }
            let uniqueNew = Array(NSOrderedSet(array: newTexts).compactMap { $0 as? String }.prefix(4))
            if !uniqueNew.isEmpty {
                notes.append("appeared: \(uniqueNew.joined(separator: ", "))")
            }
            return notes.isEmpty ? "screen updated" : notes.joined(separator: "; ")
        }

        let oldSet = Set(before.elements.map(\.label))
        let newSet = Set(after.elements.map(\.label))
        let added = newSet.subtracting(oldSet).prefix(6)
        let removed = oldSet.subtracting(newSet).prefix(4)
        if !added.isEmpty { notes.append("appeared: " + added.joined(separator: ", ")) }
        if !removed.isEmpty { notes.append("gone: " + removed.joined(separator: ", ")) }
        return notes.isEmpty ? "screen updated" : notes.joined(separator: " | ")
    }
}

// MARK: - Native Rust AX UI-Tree JSON Models

public struct UITreeNode: Decodable, Sendable, Equatable {
    public let role: String
    public let label: String
    public let value: String
    public let hint: String
    public let identifier: String
    public let x: Double
    public let y: Double
    public let w: Double
    public let h: Double
    public let clickable: Bool
    public let editable: Bool
    public let enabled: Bool
    public let selected: Bool
    public let focused: Bool
    public let flags: [String]

    enum CodingKeys: String, CodingKey {
        case role, label, value, hint, identifier, x, y, w, h, clickable, editable, enabled, selected, focused, flags
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        role = try c.decodeIfPresent(String.self, forKey: .role) ?? "text"
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
        hint = try c.decodeIfPresent(String.self, forKey: .hint) ?? ""
        identifier = try c.decodeIfPresent(String.self, forKey: .identifier) ?? ""
        x = try c.decodeIfPresent(Double.self, forKey: .x) ?? 0
        y = try c.decodeIfPresent(Double.self, forKey: .y) ?? 0
        w = try c.decodeIfPresent(Double.self, forKey: .w) ?? 0
        h = try c.decodeIfPresent(Double.self, forKey: .h) ?? 0
        clickable = try c.decodeIfPresent(Bool.self, forKey: .clickable) ?? false
        editable = try c.decodeIfPresent(Bool.self, forKey: .editable) ?? false
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        selected = try c.decodeIfPresent(Bool.self, forKey: .selected) ?? false
        focused = try c.decodeIfPresent(Bool.self, forKey: .focused) ?? false
        flags = try c.decodeIfPresent([String].self, forKey: .flags) ?? []
    }

    public init(
        role: String,
        label: String,
        value: String = "",
        hint: String = "",
        identifier: String = "",
        x: Double,
        y: Double,
        w: Double,
        h: Double,
        clickable: Bool = false,
        editable: Bool = false,
        enabled: Bool = true,
        selected: Bool = false,
        focused: Bool = false,
        flags: [String] = []
    ) {
        self.role = role
        self.label = label
        self.value = value
        self.hint = hint
        self.identifier = identifier
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.clickable = clickable
        self.editable = editable
        self.enabled = enabled
        self.selected = selected
        self.focused = focused
        self.flags = flags
    }
}

public struct UITreeSnapshot: Decodable, Sendable, Equatable {
    public let seq: UInt64
    public let arrivedMs: UInt64
    public let width: Double
    public let height: Double
    public let frontApp: String
    public let keyboard: Bool
    public let elements: [UITreeNode]

    public init(
        seq: UInt64,
        arrivedMs: UInt64,
        width: Double,
        height: Double,
        frontApp: String,
        keyboard: Bool,
        elements: [UITreeNode]
    ) {
        self.seq = seq
        self.arrivedMs = arrivedMs
        self.width = width
        self.height = height
        self.frontApp = frontApp
        self.keyboard = keyboard
        self.elements = elements
    }

    public static func decode(data: Data) -> UITreeSnapshot? {
        try? JSONDecoder().decode(UITreeSnapshot.self, from: data)
    }

    public static func decode(json: String) -> UITreeSnapshot? {
        guard let data = json.data(using: .utf8) else { return nil }
        return decode(data: data)
    }
}

// MARK: - Hybrid AX UI Tree + OCR Gap-Fill Fusion

public enum UITreeFusion {
    public struct Result: Sendable {
        public let elements: [ScreenElement]
        public let appHint: String?
        public let keyboard: Bool
        public let usedNativeTree: Bool
    }

    /// Merges the native iOS Accessibility UI Tree (primary source of truth for exact frames, roles,
    /// icon labels, switch states, and text field values) with Vision OCR gap-fill elements
    /// (for Canvas/Metal/map/image text absent from Accessibility).
    public static func merge(
        snapshot: UITreeSnapshot?,
        ocrElements: [ScreenElement],
        imageWidth: Int,
        imageHeight: Int,
        topMaskFraction: CGFloat = 0.056,
        maxElements: Int = 80
    ) -> Result {
        guard let snap = snapshot,
              snap.width > 100,
              snap.height > 100,
              !snap.elements.isEmpty else {
            return Result(elements: ocrElements, appHint: nil, keyboard: false, usedNativeTree: false)
        }

        // Reject stale cross-orientation trees (e.g. portrait AX bounds on a landscape video frame).
        if imageWidth > 0 && imageHeight > 0 {
            let axPortrait = snap.width < snap.height
            let imgPortrait = imageWidth < imageHeight
            if axPortrait != imgPortrait {
                return Result(elements: ocrElements, appHint: nil, keyboard: false, usedNativeTree: false)
            }
        }

        let sw = snap.width
        let sh = snap.height
        var combined: [ScreenElement] = []
        combined.reserveCapacity(min(maxElements, snap.elements.count + ocrElements.count))

        for node in snap.elements {
            let nx = max(0.0, min(1.0, node.x / sw))
            let ny = max(0.0, min(1.0, node.y / sh))
            let nx2 = max(nx, min(1.0, (node.x + node.w) / sw))
            let ny2 = max(ny, min(1.0, (node.y + node.h) / sh))
            let nw = nx2 - nx
            let nh = ny2 - ny
            guard nw >= 0.004 && nh >= 0.004 else { continue }

            let box = CGRect(x: nx, y: ny, width: nw, height: nh)
            let isInteractive = node.clickable || node.editable
            // Keep navigation-bar interactive controls just below the notch while filtering status bar chrome.
            let minY = isInteractive ? min(topMaskFraction, 0.045) : topMaskFraction
            if box.midY < minY { continue }

            let gx = max(0, min(1000, Int(round(box.midX * 1000.0))))
            let gy = max(0, min(1000, Int(round(box.midY * 1000.0))))

            combined.append(ScreenElement(
                id: 0,
                label: node.label,
                gridX: gx,
                gridY: gy,
                box: box,
                role: node.role,
                value: node.value,
                hint: node.hint,
                identifier: node.identifier,
                clickable: node.clickable,
                editable: node.editable,
                enabled: node.enabled,
                selected: node.selected,
                focused: node.focused,
                flags: node.flags,
                source: .axTree
            ))
        }

        guard !combined.isEmpty else {
            return Result(elements: ocrElements, appHint: nil, keyboard: false, usedNativeTree: false)
        }

        // Smart OCR gap-fill: keep any readable OCR text not already represented by an AX element nearby.
        let axCount = combined.count
        for ocr in ocrElements where combined.count < maxElements {
            let normOCR = Words.norm(ocr.label)
            guard !normOCR.isEmpty else { continue }
            let coveredByAX = combined.prefix(axCount).contains { ax in
                let padded = ax.box.insetBy(dx: -0.015, dy: -0.015)
                if padded.contains(CGPoint(x: ocr.box.midX, y: ocr.box.midY)) {
                    let normAX = Words.norm(ax.label + " " + ax.value)
                    if normAX.contains(normOCR) || normOCR.contains(normAX) || ax.isInteractive {
                        return true
                    }
                }
                let dist = hypot(Double(ax.gridX - ocr.gridX), Double(ax.gridY - ocr.gridY))
                if dist <= 55.0 {
                    let normAX = Words.norm(ax.label + " " + ax.value)
                    if !normAX.isEmpty && (normAX == normOCR || normAX.contains(normOCR) || normOCR.contains(normAX)) {
                        return true
                    }
                }
                return false
            }
            if !coveredByAX {
                combined.append(ocr)
            }
        }

        // Prioritize relevant controls when dense, then keep top-to-bottom reading order with deterministic #N IDs.
        let prioritized = UITreePrioritizer.select(combined, budget: maxElements)
        let numbered: [ScreenElement] = prioritized.enumerated().map { idx, el in
            ScreenElement(
                id: idx + 1,
                label: el.label,
                gridX: el.gridX,
                gridY: el.gridY,
                box: el.box,
                role: el.role,
                value: el.value,
                hint: el.hint,
                identifier: el.identifier,
                clickable: el.clickable,
                editable: el.editable,
                enabled: el.enabled,
                selected: el.selected,
                focused: el.focused,
                flags: el.flags,
                source: el.source
            )
        }

        let appHint = snap.frontApp.trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(
            elements: numbered,
            appHint: appHint.isEmpty ? nil : appHint,
            keyboard: snap.keyboard,
            usedNativeTree: true
        )
    }

    /// Computes a stable observation fingerprint sensitive to element roles, labels, values, flags, and layout.
    public static func fingerprint(width: Int, height: Int, elements: [ScreenElement], keyboard: Bool) -> Int {
        var hasher = Hasher()
        hasher.combine(width)
        hasher.combine(height)
        hasher.combine(keyboard)
        for el in elements.prefix(50) {
            hasher.combine(el.role)
            hasher.combine(el.label)
            hasher.combine(el.value)
            hasher.combine(el.flags)
            hasher.combine(el.gridX / 20)
            hasher.combine(el.gridY / 20)
        }
        return hasher.finalize()
    }
}

// MARK: - Intelligent UI-Tree Prioritization, Target Resolution, Batch Policy, Outcome Verification & Health Gate

/// Prioritizes focused inputs, enabled controls, and top/bottom chrome so dense screens never drop
/// Send/Submit/Tab bars when capping element count, while preserving top-to-bottom reading order.
public enum UITreePrioritizer {
    public static func score(_ el: ScreenElement) -> Int {
        var s = 0
        if el.focused { s += 100 }
        if el.editable || el.role == "search_field" || el.role == "text_field" || el.role == "secure_text_field" { s += 80 }
        if el.isInteractive && el.enabled { s += 55 }
        else if el.isInteractive { s += 15 }
        if el.isInteractive && (el.gridY < 160 || el.gridY > 820) { s += 20 }
        if el.selected { s += 15 }
        if !el.label.isEmpty { s += 12 }
        if !el.value.isEmpty { s += 8 }
        if !el.enabled { s -= 15 }
        return s
    }

    public static func select(_ elements: [ScreenElement], budget: Int) -> [ScreenElement] {
        guard budget > 0 else { return [] }
        let sortedByLayout = elements.sorted { a, b in
            if abs(a.box.midY - b.box.midY) > 0.018 { return a.box.midY < b.box.midY }
            return a.box.midX < b.box.midX
        }
        guard sortedByLayout.count > budget else { return sortedByLayout }
        let ranked = sortedByLayout.enumerated().sorted { lhs, rhs in
            let sl = score(lhs.element), sr = score(rhs.element)
            if sl != sr { return sl > sr }
            return lhs.offset < rhs.offset
        }
        let keepIndices = Set(ranked.prefix(budget).map(\.offset))
        return sortedByLayout.enumerated().compactMap { keepIndices.contains($0.offset) ? $0.element : nil }
    }
}

/// Strict, ambiguity-aware target resolver used for contacts, tabs, and specialized searches.
public enum TargetResolution<T> {
    case unique(T)
    case ambiguous([T])
    case notFound
}

public enum TargetResolver {
    /// Resolves a contact/row/tab label cleanly: exact match first, unambiguous prefix/contains only if unique.
    /// Never blindly picks the first candidate when multiple matches exist!
    public static func resolve<T>(
        query: String,
        in candidates: [T],
        label: (T) -> String,
        enabled: (T) -> Bool = { _ in true },
        preferInteractive: (T) -> Bool = { _ in true },
        allowSubstring: Bool = true
    ) -> TargetResolution<T> {
        let rawQ = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawQ.isEmpty else { return .notFound }
        let active = candidates.filter(enabled)
        guard !active.isEmpty else { return .notFound }

        func pick(_ pool: [T]) -> TargetResolution<T>? {
            guard !pool.isEmpty else { return nil }
            let interactive = pool.filter(preferInteractive)
            let narrowed = interactive.isEmpty ? pool : interactive
            return narrowed.count == 1 ? .unique(narrowed[0]) : .ambiguous(narrowed)
        }

        // 1. Exact raw case-insensitive match (preserves symbols like "+", "-", "×").
        let rawExact = active.filter { label($0).trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(rawQ) == .orderedSame }
        if let res = pick(rawExact) { return res }

        // 2. Exact normalized match (handles Arabic hamza/tashkeel normalization).
        let nq = Words.norm(rawQ)
        guard !nq.isEmpty else { return .notFound }
        let normExact = active.filter { Words.norm(label($0)) == nq }
        if let res = pick(normExact) { return res }

        guard allowSubstring else { return .notFound }

        // 3. Whole-word or prefix match (never guesses if 2+ contacts share the prefix).
        let prefix = active.filter {
            let nl = Words.norm(label($0))
            return nl.hasPrefix(nq + " ") || (nq.count >= 3 && nl.hasPrefix(nq))
        }
        if let res = pick(prefix) { return res }

        // 4. Substring match for >= 3 chars (strictly unique only).
        if nq.count >= 3 {
            let contains = active.filter { Words.norm(label($0)).contains(nq) }
            if let res = pick(contains) { return res }
        }
        return .notFound
    }
}

/// Verified multi-step batching policy (Action #20): safely chains Calculator keypads,
/// `tap <editable field> -> type/replace/type_enter`, `type/replace -> enter/key`,
/// multi-field form entry, and canvas drawing strokes without unnecessary model round-trips.
enum BatchPolicy {
    static func canContinue(
        after prev: Cmd,
        next: Cmd,
        before: ScreenObservation?,
        fresh: ScreenObservation?
    ) -> Bool {
        // 1. Canvas drawing bursts always chain cleanly on the same app.
        if prev.isDrawing && next.isDrawing {
            if let before, let fresh, !before.appHint.isEmpty, !fresh.appHint.isEmpty, before.appHint != fresh.appHint {
                return false
            }
            return true
        }
        guard let before, let fresh else { return false }
        if !before.appHint.isEmpty && !fresh.appHint.isEmpty && before.appHint != fresh.appHint {
            return false
        }
        // 2. Verified Calculator keypad sequence.
        if before.allowsKeyPair(prev, next, fresh: fresh) {
            return true
        }
        // 3. Tap editable field -> immediately type/replace/type_enter into it.
        if prev.verb == "tap", ["type", "replace", "type_enter"].contains(next.verb) {
            let tapped = before.target(prev)
            let isFieldTap = tapped?.editable == true
                || tapped?.role == "search_field"
                || tapped?.role == "text_field"
                || tapped?.role == "secure_text_field"
            if isFieldTap {
                let sameTargetRef = next.ref == nil || next.ref == tapped?.id
                let stillHasEditable = fresh.keyboard || fresh.elements.contains(where: { $0.editable || $0.role == "search_field" })
                if sameTargetRef && stillHasEditable { return true }
            }
        }
        // 4. Type / replace -> enter / special key / hide_keyboard on the same screen.
        if ["type", "replace"].contains(prev.verb), ["enter", "key", "hide_keyboard"].contains(next.verb) {
            return true
        }
        // 5. Multi-field form fill: type/replace -> tap another verified editable field still at same bounds.
        if ["type", "replace"].contains(prev.verb), next.verb == "tap", let nextEl = before.target(next),
           nextEl.editable || nextEl.role == "search_field" || nextEl.role == "text_field" || nextEl.role == "secure_text_field",
           fresh.sameTarget(nextEl.id, as: before) {
            return true
        }
        return false
    }
}

/// Post-action outcome verifier & missed-tap recovery advisor (Action #14).
enum ActionOutcomeCheck: Equatable {
    case verified(String)
    case retryTarget(ScreenElement)
    case unverified(String)
}

enum ActionOutcomeVerifier {
    static func verify(
        cmd: Cmd,
        before: ScreenObservation?,
        after: ScreenObservation?,
        visuallyChanged: Bool,
        allowRetry: Bool
    ) -> ActionOutcomeCheck {
        guard let before, let after else {
            return visuallyChanged ? .verified("screen changed") : .verified("completed")
        }
        if before.appHint != after.appHint && !after.appHint.isEmpty {
            return .verified("app -> \(after.appHint)")
        }
        if visuallyChanged || before.fingerprint != after.fingerprint || before.keyboard != after.keyboard {
            return .verified(ScreenObservation.diff(before, after))
        }
        // Zero visual and zero UI-tree change after a tap: check if target is still present for 1 automatic retry.
        if cmd.verb == "tap", allowRetry, let oldEl = before.target(cmd) {
            if let freshEl = after.element(oldEl.id), freshEl.enabled, freshEl.matches(oldEl.label) {
                return .retryTarget(freshEl)
            }
            if !oldEl.label.isEmpty, let freshUnique = after.uniqueTarget(oldEl.label) {
                return .retryTarget(freshUnique)
            }
        }
        return .unverified("no visible or state change after \(cmd.verb)")
    }
}

/// Detects clarifying questions in English & Arabic (even if ASR omits trailing `?`) so quiet-action mode
/// always lets the assistant speak clarifying questions out loud (Action #3).
public enum LiveQuestionDetector {
    private static let enStarters = [
        "which ", "who ", "what ", "where ", "when ", "do you want", "would you like",
        "should i ", "can you ", "could you ", "did you mean", "are you sure"
    ]
    private static let arStarters = [
        "اي ", "أي ", "مين ", "شو ", "وين ", "هل ", "بدك ", "تريد ", "قصدك ", "تقصد "
    ]

    public static func isClarifyingQuestion(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasSuffix("?") || trimmed.hasSuffix("؟") || trimmed.contains("?") || trimmed.contains("؟") {
            return true
        }
        guard trimmed.count <= 140 else { return false }
        let low = trimmed.lowercased()
        if enStarters.contains(where: { low.hasPrefix($0) }) { return true }
        let norm = Words.norm(trimmed)
        return arStarters.contains(where: { norm.hasPrefix(Words.norm($0)) })
    }
}

/// Execution health gate (Action #33): pauses queued physical actions immediately whenever screen capture
/// or control is lost, or when the microphone unexpectedly drops during a voice-controlled session,
/// while keeping typed-text sessions (`voiceRequired == false`) usable with mic off.
public enum ExecutionHealthVerdict: Equatable, Sendable {
    case ready
    case paused(reason: String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

public enum ExecutionHealthGate {
    public static func check(
        screenReady: Bool,
        inputReady: Bool,
        voiceRequired: Bool,
        micHealthy: Bool
    ) -> ExecutionHealthVerdict {
        if !screenReady { return .paused(reason: "screen capture unavailable") }
        if !inputReady { return .paused(reason: "phone input control unavailable") }
        if voiceRequired && !micHealthy { return .paused(reason: "microphone interrupted") }
        return .ready
    }
}

#if canImport(UIKit)
/// Swift bridge to the on-device Rust `remoteAXService` UI-tree worker (`ax-tree.rs`).
@MainActor
final class NativeUITreeClient {
    var isAvailable: Bool { phonedive_ax_tree_available() }

    /// True only when the DTX accessibility connection is actively subscribed (false while reconnecting).
    var isConnected: Bool { phonedive_ax_connected() }

    /// Latest foreground app PID reported by `remoteAXService` (`0` when unavailable/disconnected).
    var frontPID: Int32 { phonedive_ax_front_pid() }

    /// Reopens the `remoteAXService` DTX stream without disturbing the paired HID/VPN tunnel.
    func reopen() {
        phonedive_ax_reopen()
    }

    func nowMs() -> UInt64 {
        phonedive_ax_tree_now_ms()
    }

    var currentSeq: UInt64 {
        phonedive_ax_tree_seq()
    }

    var latestArrivedMs: UInt64 {
        phonedive_ax_tree_arrived_ms()
    }

    var statusSummary: String {
        let needed = phonedive_ax_tree_status_copy(nil, 0)
        guard needed > 0 else { return "unavailable" }
        var buf = [UInt8](repeating: 0, count: Int(needed))
        let copied = buf.withUnsafeMutableBufferPointer { ptr -> Int32 in
            guard let base = ptr.baseAddress else { return -1 }
            return phonedive_ax_tree_status_copy(base, ptr.count)
        }
        guard copied > 0 else { return "unavailable" }
        return String(bytes: buf.prefix(Int(copied)), encoding: .utf8) ?? "unavailable"
    }

    @discardableResult
    func requestRefresh(force: Bool = false) -> UInt64 {
        phonedive_ax_tree_request(force)
    }

    func latestSnapshot() -> UITreeSnapshot? {
        guard isAvailable else { return nil }
        let needed = phonedive_ax_tree_copy_json(nil, 0)
        guard needed > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: Int(needed))
        let copied = buf.withUnsafeMutableBufferPointer { ptr -> Int32 in
            guard let base = ptr.baseAddress else { return -1 }
            return phonedive_ax_tree_copy_json(base, ptr.count)
        }
        guard copied > 0 else { return nil }
        return UITreeSnapshot.decode(data: Data(buf.prefix(Int(copied))))
    }

    /// Waits up to `maxWaitMs` for a fresh UI tree snapshot strictly newer than `minArrivedMs`.
    /// Never returns a stale pre-action snapshot when `minArrivedMs > 0`.
    func captureFresh(minArrivedMs: UInt64, maxWaitMs: Int, forceRequest: Bool = false) async -> UITreeSnapshot? {
        guard isAvailable else { return nil }
        if let snap = latestSnapshot() {
            if minArrivedMs == 0 || snap.arrivedMs >= minArrivedMs {
                return snap
            }
        }
        _ = requestRefresh(force: forceRequest)
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(max(0, maxWaitMs)))
        while ContinuousClock.now < deadline {
            if Task.isCancelled { return nil }
            try? await Task.sleep(for: .milliseconds(35))
            let arrived = latestArrivedMs
            if arrived > 0 && (minArrivedMs == 0 || arrived >= minArrivedMs) {
                if let snap = latestSnapshot() {
                    return snap
                }
            }
        }
        if minArrivedMs == 0 {
            return latestSnapshot()
        }
        return nil
    }
}
#endif
