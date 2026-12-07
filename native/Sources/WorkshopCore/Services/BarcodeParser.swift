// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import Foundation

/// What a scanned or typed code says about a part.
public struct ParsedBarcode: Identifiable, Equatable, Sendable {
    /// Why a code could not be read, with a hint for the user.
    public enum Problem: Sendable {
        case separatorsMissing, unsupportedCode

        public var message: String {
            switch self {
            case .separatorsMissing:
                "The scanner dropped the label's field separators. Turn on control characters (GS/RS) in the scanner, or type the part number."
            case .unsupportedCode:
                "This barcode type isn't supported. Type the part number instead."
            }
        }
    }

    public var mpn: String?
    public var supplierPN: String?
    public var quantity: Int
    public var supplier: String?
    public var problem: Problem?
    public var rawValue: String

    public init(mpn: String? = nil, supplierPN: String? = nil, quantity: Int = 1,
                supplier: String? = nil, problem: Problem? = nil, rawValue: String) {
        self.mpn = mpn; self.supplierPN = supplierPN; self.quantity = quantity
        self.supplier = supplier; self.problem = problem; self.rawValue = rawValue
    }

    public var id: String { rawValue }
    public var displayLabel: String { mpn ?? supplierPN ?? rawValue }

    /// Inventory parts this code may refer to, from the best rule that finds
    /// any: manufacturer part number, then supplier part number, then value.
    /// More than one result means the user has to choose.
    public func matches(in components: [Component]) -> [Component] {
        func withPartNumber(_ number: String?) -> [Component] {
            guard let number = number.map(Self.folded), !number.isEmpty else { return [] }
            return components.filter { $0.mpn.map(Self.folded) == number }
        }
        let exact = withPartNumber(mpn)
        if !exact.isEmpty { return exact }
        // Labels without a manufacturer number are stored with the supplier's number as MPN.
        let bySupplier = withPartNumber(supplierPN)
        if !bySupplier.isEmpty { return bySupplier }
        guard let mpn else { return [] }
        return components.filter { $0.partKey == PartKey(category: $0.category, value: mpn) }
    }

    private static func folded(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// Reads MH10.8.2 bag labels (DigiKey, Mouser) and plain part numbers.
public enum BarcodeParser {
    public static func parse(_ raw: String) -> ParsedBarcode {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if code.hasPrefix("]C1") { return ParsedBarcode(problem: .unsupportedCode, rawValue: code) }

        // Some scanners send visible stand-ins, or line breaks, for the separators.
        var text = code
        for (standIn, separator) in [
            ("\u{241D}", "\u{1D}"), ("{GS}", "\u{1D}"), ("\u{1C}", "\u{1D}"),
            ("\r\n", "\u{1D}"), ("\r", "\u{1D}"), ("\n", "\u{1D}"),
            ("\u{241E}", "\u{1E}"), ("{RS}", "\u{1E}"),
            ("\u{2404}", "\u{04}"), ("{EOT}", "\u{04}"),
        ] {
            text = text.replacingOccurrences(of: standIn, with: separator, options: .literal)
        }

        let isMouser = text.hasPrefix(">[)>")
        let hasHeader = isMouser || text.hasPrefix("[)>")
        if hasHeader, !text.contains("\u{1D}") {
            // Field borders can't be guessed: part numbers may contain P and Q.
            return ParsedBarcode(problem: .separatorsMissing, rawValue: code)
        }
        guard hasHeader || text.contains("\u{1D}") || text.contains("\u{1E}") else {
            return ParsedBarcode(mpn: code.isEmpty ? nil : code, rawValue: code)
        }
        return parseLabel(text, isMouser: isMouser, raw: code)
    }

    private static func parseLabel(_ text: String, isMouser: Bool, raw: String) -> ParsedBarcode {
        let fields = text
            .split { $0 == "\u{1D}" || $0 == "\u{1E}" || $0 == "\u{04}" }
            .map { $0.trimmingCharacters(in: .whitespaces) }
        func field(_ identifier: String) -> String? {
            fields.first { $0.hasPrefix(identifier) && $0.count > identifier.count }
                .map { String($0.dropFirst(identifier.count)) }
        }
        func isDigiKeyNumber(_ s: String) -> Bool { s.uppercased().hasSuffix("-ND") }

        // 1P is the manufacturer's number. DigiKey puts its own number in 30P
        // and P; elsewhere P is the customer's or the manufacturer's number.
        let manufacturer = field("1P"), digiKey = field("30P"), other = field("P")
        let supplierPN = digiKey ?? [other, manufacturer].compactMap { $0 }.first(where: isDigiKeyNumber)
        let mpn = manufacturer.flatMap { isDigiKeyNumber($0) ? nil : $0 }
            ?? (supplierPN == nil ? other : nil)

        let quantity = field("Q").flatMap { Int($0) } ?? 1
        return ParsedBarcode(
            mpn: mpn,
            supplierPN: supplierPN,
            quantity: (1...Component.maxQuantity).contains(quantity) ? quantity : 1,
            supplier: supplierPN != nil ? "DigiKey" : isMouser ? "Mouser" : nil,
            rawValue: raw)
    }
}
