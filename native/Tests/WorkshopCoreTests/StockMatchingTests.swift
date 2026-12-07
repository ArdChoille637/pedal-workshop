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

    private func row(_ id: Int, _ value: String, category: String = "ic", link: Int? = nil,
                     quantity: Int = 1, optional: Bool = false) -> BOMItem {
        BOMItem(
            id: id, projectId: 1, componentId: link, reference: nil, category: category,
            value: value, quantity: quantity, notes: nil, isOptional: optional ? 1 : 0, createdAt: "")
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

    @Test func optionalRowsShareWhatIsLeft() {
        let bom = [row(1, "TL072", optional: true), row(2, "TL072", optional: true)]
        let one = BuildAnalyzer.availability(of: bom, components: [part(1, "TL072", quantity: 1)])
        #expect(one.mapValues(\.isEnough) == [1: false, 2: false])
        let two = BuildAnalyzer.availability(of: bom, components: [part(1, "TL072", quantity: 2)])
        #expect(two.mapValues(\.isEnough) == [1: true, 2: true])
    }

    @Test func optionalRowForAnyPartGetsWhatTheLinkedOneLeaves() {
        let bom = [row(1, "TL072", link: 1, optional: true), row(2, "TL072", optional: true)]
        func enough(_ first: Int, _ second: Int) -> [Int: Bool] {
            BuildAnalyzer.availability(
                of: bom, components: [part(1, "TL072", quantity: first), part(2, "TL072", quantity: second)]
            ).mapValues(\.isEnough)
        }
        #expect(enough(1, 0) == [1: true, 2: false])
        #expect(enough(0, 1) == [1: false, 2: true])
        #expect(enough(1, 1) == [1: true, 2: true])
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
        repicked.link(to: part(3, "10k", quantity: 1, category: "resistor"))
        #expect(repicked.applied(to: linked).componentId == 3)
    }

    @Test func changingThePartAfterPickingALinkDropsIt() {
        var form = BOMItemForm()
        form.link(to: part(3, "10k", quantity: 1, category: "resistor"))
        #expect(form.value == "10k" && !form.dropsLink)
        form.value = "47k"
        #expect(form.dropsLink)
        #expect(form.savedComponentId == nil)
    }

    // MARK: - Linked and shared stock

    @Test func linkedRowUsesOnlyTheLinkedPart() {
        let film = part(1, "100nF", quantity: 0, category: "capacitor")
        let ceramic = part(2, "100nF", quantity: 50, category: "capacitor")
        let bom = [row(1, "100nF", category: "capacitor", link: 1)]
        let list = BuildAnalyzer.shoppingList(
            for: bom, components: [film, ceramic], listings: [listing(1, price: 0.5), listing(2, price: 0.02)])

        #expect(!isReady(bom, [film, ceramic]))
        #expect(BuildAnalyzer.availability(of: bom, components: [film, ceramic])[1]
                == PartAvailability(onHand: 0, isEnough: false))
        #expect(list.lines.first?.listing?.price == 0.5)
    }

    @Test func unlinkedRowsGetWhatLinkedRowsLeave() {
        let stock = [part(1, "100nF", quantity: 2, category: "capacitor"),
                     part(2, "100nF", quantity: 1, category: "capacitor")]
        let linked = row(1, "100nF", category: "capacitor", link: 1, quantity: 2)

        #expect(isReady([linked, row(2, "100nF", category: "capacitor")], stock))

        let tooMany = [linked, row(2, "100nF", category: "capacitor", quantity: 2)]
        #expect(!isReady(tooMany, stock))
        #expect(BuildAnalyzer.availability(of: tooMany, components: stock)[2]
                == PartAvailability(onHand: 1, isEnough: false))
        #expect(BuildAnalyzer.shoppingList(for: tooMany, components: stock, listings: []).lines.map(\.quantity) == [1])
    }

    @Test func linkedAndUnlinkedRowsOfOnePartAreOneLine() {
        let bom = [row(1, "TL072", link: 1), row(2, "tl072")]
        let stock = [part(1, "TL072", quantity: 1)]
        #expect(BuildAnalyzer.shoppingList(for: bom, components: stock, listings: []).lines.map(\.quantity) == [1])
        #expect(BuildAnalyzer.analyze(projects: [project], bomItems: bom, components: stock)
            .arna13.first?.missingCount == 1)
    }

    @Test func missingSubstituteHasTheSameNameEverywhere() {
        let bom = [row(1, "JRC4558", link: 7)]
        let stock = [part(7, "TL072", quantity: 0)]
        let tiers = BuildAnalyzer.analyze(projects: [project], bomItems: bom, components: stock)
        #expect(tiers.arna13.first?.missingParts.map(\.value) == ["TL072"])
        #expect(BuildAnalyzer.shoppingList(for: bom, components: stock, listings: []).lines.map(\.value) == ["TL072"])
    }

    @Test func enclosuresAndOptionalRowsShareStockToo() {
        let boxes = [row(1, "125B", category: "enclosure"), row(2, "125B", category: "enclosure")]
        let box = [part(1, "125B", quantity: 1, category: "enclosure")]
        #expect(BuildAnalyzer.availability(of: boxes, components: box).values.allSatisfy { !$0.isEnough })

        let chips = [row(1, "TL072"), row(2, "TL072", optional: true)]
        let levels = BuildAnalyzer.availability(of: chips, components: [part(1, "TL072", quantity: 1)])
        #expect(levels[1]?.isEnough == true)
        #expect(levels[2]?.isEnough == false)
    }

    @Test(arguments: ["complete", "archived"])
    func finishedProjectsAreInNoTier(status: String) {
        var done = project
        done.status = status
        let tiers = BuildAnalyzer.analyze(
            projects: [done], bomItems: [row(1, "TL072")], components: [part(1, "TL072", quantity: 1)])
        #expect(tiers.ready.isEmpty && tiers.arna13.isEmpty && tiers.arna4Plus.isEmpty)
    }

    @Test func projectWithoutRequiredPartsIsNotReady() {
        #expect(!isReady([row(1, "125B", category: "enclosure"), row(2, "LED", optional: true)], []))
    }

    @Test func oddQuantitiesInFilesNeitherCancelNorCrash() {
        let stock = [part(1, "TL072", quantity: .max), part(2, "TL072", quantity: .max),
                     part(3, "PT2399", quantity: -3)]
        let bom = [row(1, "TL072", quantity: .max), row(2, "PT2399", quantity: 2), row(3, "PT2399", quantity: -2)]
        let tiers = BuildAnalyzer.analyze(projects: [project], bomItems: bom, components: stock)
        #expect(tiers.arna13.first?.missingParts.map(\.shortfall) == [2])
        #expect(BuildAnalyzer.summary(components: stock, projects: [], tiers: tiers).totalComponents > 0)
    }

    // MARK: - Prices

    @Test func unusablePricesAreNeverTheCheapest() {
        var reel = listing(1, price: 0.004)
        reel.minQuantity = 5000
        var yen = listing(1, price: 0.5)
        yen.currency = "JPY"
        let prices = [listing(1, price: 0), reel, yen, listing(1, price: 1)]
        #expect(BuildAnalyzer.cheapest(prices)?.price == 1)
        #expect(BuildAnalyzer.cheapest(prices, quantity: 5000)?.price == 0.004)
        #expect(BuildAnalyzer.cheapest([listing(1, price: 0)]) == nil)
    }

    // MARK: - Value units

    @Test func unitFieldCountsOnlyForBareNumbers() {
        func capacitor(_ value: String, _ unit: String) -> Component {
            var c = part(1, value, quantity: 1, category: "capacitor")
            c.valueUnit = unit
            return c
        }
        #expect(capacitor("10", "uF").partKey == PartKey(category: "capacitor", value: "10uF"))
        #expect(capacitor("10", "uF").partKey != capacitor("10", "pF").partKey)
        #expect(capacitor("100nF", "farad").partKey == PartKey(category: "capacitor", value: "100n"))
    }
}
