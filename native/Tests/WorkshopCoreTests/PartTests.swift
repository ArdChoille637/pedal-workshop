// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import Foundation
import Testing
@testable import WorkshopCore

@Suite struct PartValueTests {

    private func same(_ a: String, _ b: String, _ category: String) -> Bool {
        PartKey(category: category, value: a) == PartKey(category: category, value: b)
    }

    @Test(arguments: [
        ("4k7", "4.7k"), ("4k7", "4700"), ("4.7 kΩ", "4k7"), ("10 k\u{2126}", "10k"), ("1R5", "1.5"),
        ("0R1", "0.1"), ("R47", "0.47"), ("2R2", "2.2R"), ("470 R", "470"), ("1k", "1k0"), ("1k", "1.0k"),
        ("1M", "1Meg"), ("1M", "1000k"), ("10k\n", "10k"), ("10\u{A0}k", "10K ohms"), ("4.7kr", "4k7"),
    ])
    func sameResistor(a: String, b: String) { #expect(same(a, b, "resistor")) }

    @Test(arguments: [
        ("100n", "100nF"), ("100n", "0.1uF"), ("100nF", ".1µF"), ("1uF", "1\u{3BC}F"), ("2n2", "2.2nF"),
        ("4n7F", "4.7nF"), ("4u7", "4.7 uF"), ("1000pF", "1nF"),
    ])
    func sameCapacitor(a: String, b: String) { #expect(same(a, b, "capacitor")) }

    @Test(arguments: [
        ("B100K", "100k linear"), ("A100k", "100k audio"), ("100kA", "100k log"), ("C500K", "500k reverse log"),
        ("B1M", "1000k lin"), ("100k linear taper", "b100k"), ("100k", "100 kΩ"),
    ])
    func samePot(a: String, b: String) { #expect(same(a, b, "potentiometer")) }

    @Test(arguments: [("100mH", "0.1H"), ("10uH", "10000nH"), ("4u7", "4.7µH")])
    func sameInductor(a: String, b: String) { #expect(same(a, b, "inductor")) }

    @Test(arguments: [
        ("1k", "10k", "resistor"), ("10k", "10k 1%", "resistor"), ("r", "0", "resistor"),
        ("10nF", "10uF", "capacitor"), ("100", "100pF", "capacitor"),
        ("A100k", "B100k", "potentiometer"), ("100k", "B100k", "potentiometer"),
        ("B100K dual", "B100K", "potentiometer"), ("1mH", "1H", "inductor"),
        ("1N4148", "1.4148n", "diode"), ("2N2", "2.2n", "transistor"), ("470R", "470", "ic"),
    ])
    func different(a: String, b: String, category: String) { #expect(!same(a, b, category)) }

    @Test func otherPartsCompareAsTrimmedText() {
        #expect(same(" tl072\n", "TL072", "ic"))
        #expect(PartKey(category: " Resistor ", value: "1k") == PartKey(category: "resistor", value: "1K"))
    }
}

@Suite struct BarcodeTests {
    private let gs = "\u{1D}", rs = "\u{1E}"

    private func part(_ id: Int, _ category: String, _ value: String, mpn: String? = nil) -> Component {
        Component(id: id, category: category, value: value, mpn: mpn, quantity: 0, minQuantity: 0,
                  createdAt: "", updatedAt: "")
    }

    private func label(header: String, _ fields: [String]) -> String {
        "\(header)\(rs)06\(gs)\(fields.joined(separator: gs))\(rs)\u{04}"
    }

    @Test func digiKeyLabel() {
        let code = BarcodeParser.parse(label(header: "[)>", [
            "PCF14JT10K0CT-ND", "1PCF14JT10K0", "30PCF14JT10K0CT-ND", "Q100", "11Z500"]))
        #expect(code.mpn == "CF14JT10K0")
        #expect(code.supplierPN == "CF14JT10K0CT-ND")
        #expect(code.supplier == "DigiKey")
        #expect(code.quantity == 100)
    }

    @Test func digiKeyCustomerReferenceIsNotThePartNumber() {
        let code = BarcodeParser.parse(label(header: "[)>", ["PMY-REF", "30P296-1775-5-ND", "Q5"]))
        #expect(code.mpn == nil)
        #expect(code.supplierPN == "296-1775-5-ND")
    }

    @Test func mouserLabel() {
        let code = BarcodeParser.parse(label(header: ">[)>", ["K12345", "1PNE5532P", "Q25"]))
        #expect(code.mpn == "NE5532P")
        #expect(code.supplierPN == nil)
        #expect(code.supplier == "Mouser")
        #expect(code.quantity == 25)
    }

    @Test(arguments: ["Q9223372036854775807", "Q100000", "Q0", "Q-5", "Q99999999999999999999"])
    func absurdQuantityIsIgnored(field: String) {
        #expect(BarcodeParser.parse(label(header: "[)>", ["1PX", field])).quantity == 1)
    }

    @Test(arguments: ["[)>06PABC1PXYZQ10", ">[)>061PNE5532PQ25", "[)>\u{1E}061PXYZQ10\u{1E}\u{04}"])
    func labelWithoutSeparatorsIsReported(raw: String) {
        let code = BarcodeParser.parse(raw)
        #expect(code.problem == .separatorsMissing)
        #expect(code.mpn == nil)
    }

    @Test(arguments: ["[)>{RS}06{GS}1PXYZ{GS}Q10{RS}{EOT}", "[)>\u{241E}06\u{241D}1PXYZ\u{241D}Q10"])
    func visibleSeparatorsWork(raw: String) {
        let code = BarcodeParser.parse(raw)
        #expect(code.mpn == "XYZ")
        #expect(code.quantity == 10)
    }

    @Test func otherCodes() {
        #expect(BarcodeParser.parse("]C10101234567890128").problem == .unsupportedCode)
        #expect(BarcodeParser.parse(" TL072CP\n").mpn == "TL072CP")
    }

    @Test func partNumberBeatsAnEarlierValueMatch() {
        let parts = [part(1, "ic", "TL072CP"), part(2, "ic", "TL072", mpn: "tl072cp")]
        #expect(BarcodeParser.parse("TL072CP").matches(in: parts).map(\.id) == [2])
    }

    @Test func ambiguousValueReturnsEveryCandidate() {
        let parts = [part(1, "potentiometer", "10k"), part(2, "resistor", "10k"), part(3, "resistor", "1k")]
        #expect(BarcodeParser.parse("10k").matches(in: parts).map(\.id) == [1, 2])
        #expect(BarcodeParser.parse("[)>06broken").matches(in: parts).isEmpty)
    }

    @Test func partStoredUnderTheSupplierNumberMatches() {
        let parts = [part(1, "ic", "x", mpn: "296-1775-5-ND")]
        let code = ParsedBarcode(mpn: "TL072CP", supplierPN: "296-1775-5-ND", rawValue: "")
        #expect(code.matches(in: parts).map(\.id) == [1])
    }

    @Test func newPartKeepsTheScannedQuantity() {
        let form = ComponentForm(barcode: ParsedBarcode(mpn: "X1", supplierPN: "X1-ND", rawValue: ""), quantity: 100)
        #expect(form.quantity == 100)
        #expect(form.value == "X1" && form.mpn == "X1")
    }

    @Test func priceSearchPrefersThePartNumber() {
        #expect(part(1, "ic", "TL072", mpn: "TL072CP").priceSearchQuery == "TL072CP")
        #expect(part(1, "ic", "TL072", mpn: " ").priceSearchQuery == "TL072 ic")
        #expect(part(1, "hardware", "knob").priceSearchQuery == "knob")
    }
}
