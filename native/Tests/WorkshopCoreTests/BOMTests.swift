// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import Foundation
import Testing
@testable import WorkshopCore

private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("pw-tests-\(UUID().uuidString)", isDirectory: true)
}

private func bomForm(_ category: String, _ value: String, quantity: Int = 1,
                     optional: Bool = false) -> BOMItemForm {
    var form = BOMItemForm()
    form.category = category
    form.value = value
    form.quantity = quantity
    form.isOptional = optional
    return form
}

private func stockForm(_ category: String, _ value: String, quantity: Int) -> ComponentForm {
    var form = ComponentForm()
    form.category = category
    form.value = value
    form.quantity = quantity
    return form
}

@Suite struct BOMEditingTests {

    @Test func editSurvivesReloadAndKeepsIdentity() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalDataStore(directory: directory)
        let project = try await store.addProject(ProjectForm(name: "Test Fuzz"))
        let original = try await store.addBOMItem(bomForm("resistor", "10k"), projectId: project.id)

        var form = BOMItemForm(from: original)
        form.value = "47k"
        form.quantity = 3
        form.reference = "R7"
        form.isOptional = true
        _ = try await store.updateBOMItem(form.applied(to: original))

        let reloaded = try await LocalDataStore(directory: directory).fetchBOMItems(projectId: project.id)
        let item = try #require(reloaded.first)
        #expect(reloaded.count == 1)
        #expect(item.id == original.id)
        #expect(item.createdAt == original.createdAt)
        #expect(item.value == "47k")
        #expect(item.quantity == 3)
        #expect(item.reference == "R7")
        #expect(item.isOptional == 1)
    }

    @Test func unchangedFormLeavesItemUnchanged() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalDataStore(directory: directory)
        let item = try await store.addBOMItem(bomForm("capacitor", "100n"), projectId: 1)

        #expect(BOMItemForm(from: item).applied(to: item) == item)
    }

    @Test @MainActor func editingQuantityUpdatesBuildReadiness() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = LocalDataStore(directory: directory)
        let project = try await data.addProject(ProjectForm(name: "Test Boost"))
        _ = try await data.addComponent(stockForm("ic", "TEST-IC", quantity: 1))
        let item = try await data.addBOMItem(bomForm("ic", "TEST-IC"), projectId: project.id)

        let store = WorkshopStore(store: data)
        await store.loadAll()
        #expect(store.buildTiers?.ready.contains { $0.projectId == project.id } == true)

        var form = BOMItemForm(from: item)
        form.quantity = 2
        try await store.updateBOMItem(form.applied(to: item))

        #expect(store.error == nil)
        #expect(store.buildTiers?.ready.contains { $0.projectId == project.id } == false)
        #expect(store.bomItems(for: project).first?.quantity == 2)
    }
}

@Suite struct BuildAnalyzerTests {

    /// Runs the analyzer for one project and returns how many parts it is missing.
    private func missing(bom: [BOMItemForm], stock: [ComponentForm]) async throws -> Int {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalDataStore(directory: directory)
        let project = try await store.addProject(ProjectForm(name: "Analyzer"))
        var rows: [BOMItem] = []
        for form in bom { rows.append(try await store.addBOMItem(form, projectId: project.id)) }
        var parts: [Component] = []
        for form in stock { parts.append(try await store.addComponent(form)) }
        // Only the parts added here count as stock, not the bundled sample inventory.
        let tiers = BuildAnalyzer.analyze(projects: [project], bomItems: rows, components: parts)
        let status = (tiers.ready + tiers.arna13 + tiers.arna4Plus).first
        return try #require(status).missingCount
    }

    @Test(arguments: [("4k7", "4.7k"), ("470R", "470 ohm"), ("10K Ohm", "10k"), ("2n2", "2.2n")])
    func differentSpellingsOfAValueMatch(wanted: String, onHand: String) async throws {
        let count = try await missing(bom: [bomForm("resistor", wanted)],
                                      stock: [stockForm("resistor", onHand, quantity: 1)])
        #expect(count == 0)
    }

    @Test func repeatedLinesShareTheSameStock() async throws {
        let count = try await missing(
            bom: [bomForm("resistor", "10k"), bomForm("resistor", "10k")],
            stock: [stockForm("resistor", "10k", quantity: 1)])
        #expect(count == 1)
    }

    @Test func optionalPartsAndEnclosureDoNotBlockABuild() async throws {
        let count = try await missing(
            bom: [bomForm("resistor", "10k"), bomForm("diode", "1N4148", optional: true),
                  bomForm("enclosure", "125B")],
            stock: [stockForm("resistor", "10k", quantity: 1)])
        #expect(count == 0)
    }
}
