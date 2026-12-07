// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import Foundation

/// Identifies a part for stock matching. Two spellings of the same part
/// ("4k7" and "4.7 kΩ", "100n" and "0.1µF") give equal keys.
struct PartKey: Hashable, Comparable {
    let category: String
    let value: String
    /// True when the value was read as an electrical quantity, not as text.
    let isNumeric: Bool

    init(category: String, value: String) {
        self.category = category.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parsed = PartValue.parse(text, category: self.category)
        self.value = parsed ?? text
        isNumeric = parsed != nil
    }

    /// True for the same part, and for a pot with a taper when `wanted` names
    /// only the resistance. Used for links the user made, never to match stock.
    func satisfies(_ wanted: PartKey) -> Bool {
        self == wanted
            || (category == "potentiometer" && wanted.category == category
                && isNumeric && wanted.isNumeric && value.dropFirst() == wanted.value)
    }

    static func < (a: PartKey, b: PartKey) -> Bool {
        (a.category, a.value) < (b.category, b.value)
    }
}

extension Component {
    /// Largest stock quantity the app accepts for a part.
    public static let maxQuantity = 99_999

    /// The value with its unit when the value alone is a bare number ("10" +
    /// "uF"). A value with its own unit ignores `valueUnit`: the sample data
    /// pairs "100nF" with "farad".
    public var displayValue: String {
        let number = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let unit = valueUnit?.trimmingCharacters(in: .whitespacesAndNewlines), !unit.isEmpty,
              !["ohm", "ohms", "r", "ω"].contains(unit.lowercased()),
              number.allSatisfy({ $0.isASCIIDigit || $0 == "." }),
              PartKey(category: category, value: number + unit).isNumeric
        else { return value }
        return number + unit
    }

    /// What to search suppliers for: the exact part number when there is one.
    public var priceSearchQuery: String {
        let partNumber = (mpn ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !partNumber.isEmpty { return partNumber }
        let vague: Set = ["other", "hardware", "consumable"]
        return vague.contains(category.lowercased()) ? displayValue : "\(displayValue) \(category)"
    }

    var partKey: PartKey { PartKey(category: category, value: displayValue) }
}

/// Reads resistor, potentiometer, capacitor and inductor values as exact numbers.
/// Other categories are never parsed: "1N4148" and "2N3904" are names, not nanofarads.
private enum PartValue {
    /// A key such as "ohm4700", or nil when the text is not fully understood.
    /// Expects lowercase input.
    static func parse(_ text: String, category: String) -> String? {
        switch category {
        case "resistor":
            let s = text.filter { !$0.isWhitespace }
            // A value in nanofarads filed under resistors still has one meaning.
            return ohms(s) ?? farads(s)
        case "potentiometer": return pot(text.filter { !$0.isWhitespace })
        case "capacitor":     return farads(text.filter { !$0.isWhitespace })
        case "inductor":      return henries(text.filter { !$0.isWhitespace })
        default:              return nil
        }
    }

    // Longest first, so "antilog" is not read as "log".
    private static let tapers: [(word: String, code: String)] = [
        ("reverseaudio", "c"), ("logarithmic", "a"), ("reverselog", "c"), ("antilog", "c"),
        ("reverse", "c"), ("linear", "b"), ("audio", "a"), ("log", "a"), ("lin", "b"), ("rev", "c"),
        ("a", "a"), ("b", "b"), ("c", "c"), ("w", "w"),
    ]

    /// Taper plus resistance, using the modern code (A = audio, B = linear).
    /// Without a taper the key is the bare resistance, which matches no taper.
    private static func pot(_ text: String) -> String? {
        let s = text.hasSuffix("taper") ? String(text.dropLast(5)) : text
        for (word, code) in tapers {
            if s.hasSuffix(word), let r = ohms(String(s.dropLast(word.count))) { return code + r }
            if s.hasPrefix(word), let r = ohms(String(s.dropFirst(word.count))) { return code + r }
        }
        return ohms(s)
    }

    private static func ohms(_ text: String) -> String? {
        var s = text
        for unit in ["ohms", "ohm", "ω"] where s.hasSuffix(unit) {
            s.removeLast(unit.count)
            break
        }
        if s.hasSuffix("kr") || s.hasSuffix("mr") { s.removeLast() }
        // "r47" is 0.47 ohm.
        if s.hasPrefix("r"), s.dropFirst().first?.isASCIIDigit == true { s = "0" + s }
        // "m" means mega here: milliohm parts don't occur in pedals.
        return number(s, ["": 1, "r": 1, "k": 1_000, "m": 1_000_000, "meg": 1_000_000, "g": 1_000_000_000])
            .map { "ohm\($0)" }
    }

    /// In picofarads. A bare number is not accepted, because its unit is unknown.
    private static func farads(_ text: String) -> String? {
        var s = microAsU(text)
        if s.hasSuffix("f") { s.removeLast() }
        return number(s, ["p": 1, "n": 1_000, "u": 1_000_000]).map { "pf\($0)" }
    }

    /// In nanohenries. "m" means milli here.
    private static func henries(_ text: String) -> String? {
        var s = microAsU(text)
        let hasUnit = s.hasSuffix("h")
        if hasUnit { s.removeLast() }
        var scales: [String: Decimal] = ["n": 1, "u": 1_000, "m": 1_000_000]
        if hasUnit { scales[""] = 1_000_000_000 }
        return number(s, scales).map { "nh\($0)" }
    }

    /// The micro sign and the Greek letter mu look alike but are different characters.
    private static func microAsU(_ s: String) -> String {
        String(s.map { $0 == "\u{B5}" || $0 == "\u{3BC}" ? "u" : $0 })
    }

    /// "4.7k" or "4k7": digits, a multiplier, then optional decimals.
    private static func number(_ s: String, _ scales: [String: Decimal]) -> Decimal? {
        let head = s.prefix { $0.isASCIIDigit || $0 == "." }
        let unit = s.dropFirst(head.count).prefix { !$0.isASCIIDigit }
        let tail = s.dropFirst(head.count + unit.count)
        guard let scale = scales[String(unit)],
              head.contains(where: \.isASCIIDigit), tail.allSatisfy(\.isASCIIDigit),
              head.filter({ $0 == "." }).count <= (tail.isEmpty ? 1 : 0),
              head.count + tail.count <= 15,   // stays exact in Decimal
              let n = Decimal(string: tail.isEmpty ? "0\(head)" : "\(head).\(tail)")
        else { return nil }
        return n * scale
    }
}

extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
