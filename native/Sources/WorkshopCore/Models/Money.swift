// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import Foundation

/// Reading and showing amounts of money.
public enum Money {
    /// Up to 4 decimals, because single resistors can cost less than a cent.
    public static func format(_ amount: Double, currency: String) -> String {
        amount.formatted(.currency(code: currency).precision(.fractionLength(2...4)))
    }

    /// Reads "$1,234.50", "0,49 €" or "kr. 12". Returns nil for text that is
    /// not one non-negative amount.
    public static func parse(_ text: String, currency: String) -> Double? {
        guard let first = text.firstIndex(where: \.isASCIIDigit),
              let last = text.lastIndex(where: \.isASCIIDigit),
              !text[..<first].contains(where: { $0 == "-" || $0 == "\u{2212}" || $0 == "(" })
        else { return nil }
        // ".50" has its decimal point before the first digit.
        let leadingPoint = text[..<first].hasSuffix(".") && !text[..<first].dropLast().contains(where: \.isLetter)
        let number = (leadingPoint ? "0." : "")
            + text[first...last].filter { !$0.isWhitespace && $0 != "'" && $0 != "\u{2019}" }
        guard number.allSatisfy({ $0.isASCIIDigit || $0 == "." || $0 == "," }) else { return nil }

        let decimalMark: Character?
        if let lastMark = number.last(where: { !$0.isASCIIDigit }) {
            let parts = number.split(separator: lastMark, omittingEmptySubsequences: false)
            if parts.count > 2 {
                decimalMark = nil                          // repeated, so it groups thousands
            } else if lastMark == "," && !number.contains(".") {
                // "1,234" is a thousand in some countries and one point two in others.
                let commaGroups: Set = ["USD", "GBP", "CAD", "AUD", "NZD", "JPY"]
                let groups = parts[1].count == 3 && parts[0] != "0" && commaGroups.contains(currency)
                decimalMark = groups ? nil : ","
            } else {
                decimalMark = lastMark
            }
        } else {
            decimalMark = nil
        }
        // Badly grouped digits are a typo: "15.0.0" must not become 1500.
        let whole = decimalMark.flatMap { number.lastIndex(of: $0) }.map { number[..<$0] } ?? number[...]
        guard isGrouped(whole) else { return nil }
        return Double(String(number.compactMap { c -> Character? in
            c.isASCIIDigit ? c : c == decimalMark ? "." : nil
        }))
    }

    /// Plain digits, or groups such as "1,234,567" and the Indian "12,34,567".
    private static func isGrouped(_ digits: Substring) -> Bool {
        guard let mark = digits.first(where: { !$0.isASCIIDigit }) else { return true }
        let groups = digits.split(separator: mark, omittingEmptySubsequences: false)
        return groups.allSatisfy { $0.allSatisfy(\.isASCIIDigit) }
            && (1...3).contains(groups[0].count)
            && groups.dropFirst().dropLast().allSatisfy { (2...3).contains($0.count) }
            && groups[groups.count - 1].count == 3
    }
}

/// A link that is safe to open: http or https with a host. Saved links come
/// from a file the user may have edited or received from someone else.
public func webURL(from text: String?) -> URL? {
    guard let url = text.flatMap({ URL(string: $0) }),
          ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
          url.host()?.isEmpty == false
    else { return nil }
    return url
}
