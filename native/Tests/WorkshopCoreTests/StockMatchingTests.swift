// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import Foundation
import Testing
@testable import WorkshopCore

/// The parts-list dot (`availability`) and the dashboard (`analyze`) must agree.
@Suite struct StockMatchingTests {

    private let project = Project(
        id: 1, name: "P", slug: "p", effectType: nil, status: "design",
        description: nil, notes: nil, schematicId: nil, createdAt: "", updatedAt: "")

    private func part(_ id: Int, _ value: String, quantity: Int, category: String = "ic") -> Component {
        Component(
            id: id, category: category, subcategory: nil, value: value, valueNumeric: nil,
            valueUnit: nil, package: nil, description: nil, manufacturer: nil, mpn: nil,
            quantity: quantity, minQuantity: 0, location: nil, notes: nil,
            createdAt: "", updatedAt: "")
    }

    private func row(_ id: Int, _ value: String, category: String = "ic", link: Int? = nil) -> BOMItem {
        BOMItem(
            id: id, projectId: 1, componentId: link, reference: nil, category: category,
            value: value, quantity: 1, notes: nil, isOptional: 0, createdAt: "")
    }

    private func isReady(_ bom: [BOMItem], _ stock: [Component]) -> Bool {
        !BuildAnalyzer.analyze(projects: [project], bomItems: bom, components: stock).ready.isEmpty
    }

    @Test func alternativeSpellingShowsAsInStock() {
        let bom = [row(1, "4k7", category: "resistor")]
        let stock = [part(1, "4.7k", quantity: 5, category: "resistor")]

        #expect(BuildAnalyzer.availability(of: bom, components: stock)[1]
                == PartAvailability(onHand: 5, isEnough: true))
        #expect(isReady(bom, stock))
    }

    @Test func rowsSharingTooLittleStockAreAllShort() {
        let bom = [row(1, "TL072"), row(2, "TL072")]
        let stock = [part(1, "TL072", quantity: 1)]

        let levels = BuildAnalyzer.availability(of: bom, components: stock)
        #expect(levels[1]?.isEnough == false)
        #expect(levels[2]?.isEnough == false)
        #expect(!isReady(bom, stock))
    }

    @Test func linkedSubstituteCountsInBothPlaces() {
        let bom = [row(1, "JRC4558", link: 7)]
        let stock = [part(7, "TL072", quantity: 2)]

        #expect(BuildAnalyzer.availability(of: bom, components: stock)[1]?.isEnough == true)
        #expect(isReady(bom, stock))
    }

    @Test func unknownPartHasNoStockEntry() {
        let bom = [row(1, "PT2399")]

        #expect(BuildAnalyzer.availability(of: bom, components: []).isEmpty)
        #expect(!isReady(bom, []))
    }

    private func listing(_ componentId: Int, price: Double, inStock: Bool = true) -> SupplierListing {
        SupplierListing(
            id: Int(price * 100), supplierId: 1, componentId: componentId, sku: "SKU", title: "",
            price: price, currency: "USD", inStock: inStock, url: nil, lastChecked: "")
    }

    @Test func shoppingListBuysOnlyTheShortfallAtTheCheapestPrice() {
        let bom = [row(1, "TL072"), row(2, "TL072"), row(3, "TL072"), row(4, "PT2399")]
        let stock = [part(1, "TL072", quantity: 1)]
        let prices = [listing(1, price: 0.9), listing(1, price: 0.5),
                      listing(1, price: 0.1, inStock: false)]

        let list = BuildAnalyzer.shoppingList(for: bom, components: stock, listings: prices)

        #expect(list.lines.map(\.value) == ["PT2399", "TL072"])
        #expect(list.lines.map(\.quantity) == [1, 2])
        #expect(list.unpricedCount == 1)
        #expect(list.total?.amount == 1.0)
    }

    @Test func shoppingListSkipsOptionalPartsButKeepsTheEnclosure() {
        var optional = row(1, "1N4148", category: "diode")
        optional.isOptional = 1
        let bom = [optional, row(2, "125B", category: "enclosure")]

        let list = BuildAnalyzer.shoppingList(for: bom, components: [], listings: [])

        #expect(list.lines.map(\.value) == ["125B"])
        #expect(list.total?.amount == nil)
    }

    @Test func changingThePartDropsTheOldLink() {
        let linked = row(1, "10k", category: "resistor", link: 3)

        var changed = BOMItemForm(from: linked)
        changed.value = "47k"
        #expect(changed.applied(to: linked).componentId == nil)

        var respelled = BOMItemForm(from: linked)
        respelled.value = "10K ohm"
        #expect(respelled.applied(to: linked).componentId == 3)

        var repicked = BOMItemForm(from: linked)
        repicked.value = "47k"
        repicked.componentId = 3
        repicked.pickedLink = true
        #expect(repicked.applied(to: linked).componentId == 3)
    }
}
