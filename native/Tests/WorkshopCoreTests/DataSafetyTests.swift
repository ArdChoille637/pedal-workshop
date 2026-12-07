// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import Foundation
import Testing
@testable import WorkshopCore

/// A temporary data folder.
private struct Folder {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("pw-tests-\(UUID().uuidString)", isDirectory: true)

    /// `empty` starts with no parts and no projects instead of the samples.
    init(empty: Bool = true) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if empty { try write("[]", to: "components") }
    }

    func remove() {
        setWritable(true)
        try? FileManager.default.removeItem(at: url)
    }

    func open() -> LocalDataStore { LocalDataStore(directory: url) }
    func file(_ name: String) -> URL { url.appendingPathComponent("\(name).json") }
    func write(_ text: String, to name: String) throws { try Data(text.utf8).write(to: file(name)) }
    func read(_ name: String) throws -> String { try String(contentsOf: file(name), encoding: .utf8) }
    func delete(_ name: String) throws { try FileManager.default.removeItem(at: file(name)) }
    func files() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: url.path).sorted() }

    func setWritable(_ writable: Bool) {
        try? FileManager.default.setAttributes([.posixPermissions: writable ? 0o755 : 0o555], ofItemAtPath: url.path)
    }
}

private func partForm(_ value: String, quantity: Int = 0, category: String = "resistor") -> ComponentForm {
    var form = ComponentForm()
    form.category = category
    form.value = value
    form.quantity = quantity
    return form
}

private func rowForm(_ value: String, link: Component? = nil) -> BOMItemForm {
    var form = BOMItemForm()
    form.value = value
    if let link { form.link(to: link) }
    return form
}

private func named(_ name: String) -> ClientForm {
    var form = ClientForm()
    form.name = name
    return form
}

private func result(price: Double?) -> SupplierSearchResult {
    SupplierSearchResult(id: "mouser-1", supplierSlug: "mouser", supplierName: "Mouser", sku: "1", title: "",
                         price: price, currency: "USD", minQuantity: 1, inStock: true, stockQty: 1, url: nil)
}

@Suite struct FileSafetyTests {

    @Test func samplesComeOnlyWithTheFirstLaunch() async throws {
        let folder = try Folder(empty: false)
        defer { folder.remove() }
        #expect(try await folder.open().projects().isEmpty == false)
        #expect(try await folder.open().components().isEmpty == false)

        try folder.delete("components")
        #expect(try await folder.open().components().isEmpty)
    }

    @Test(arguments: ["components", "projects", "bom_items", "clients", "jobs", "supplier_listings"])
    func unreadableFileIsLeftAloneAndBlocksOnlyItself(name: String) async throws {
        let folder = try Folder(empty: false)
        defer { folder.remove() }
        _ = await folder.open().snapshot()
        try folder.write("[{", to: name)
        let before = try folder.files()

        let data = folder.open()
        for _ in 1...2 {
            let snapshot = await data.snapshot(reload: true)
            #expect(snapshot.failures.count == 1)
            #expect(snapshot.failures.first?.contains("\(name).json") == true)
        }
        // Writes to the broken collection, or that need it for safe ids, are refused.
        await #expect(throws: DataError.self) {
            switch name {
            case "components", "bom_items", "supplier_listings": _ = try await data.addComponent(partForm("1k"))
            case "projects": _ = try await data.addProject(ProjectForm(name: "P"))
            default: _ = try await data.addClient(named("C"))
            }
        }
        #expect(try folder.read(name) == "[{")
        #expect(try folder.files() == before)
    }

    @Test func brokenSchematicIndexIsNotReplaced() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        try folder.write("[{", to: "schematics")
        #expect(await folder.open().snapshot().failures.count == 1)
        #expect(try folder.read("schematics") == "[{")
    }

    @Test func failedSavesCanBeRetriedWithoutCountingTwice() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let data = folder.open()
        let part = try await data.addComponent(partForm("1k", quantity: 5))

        folder.setWritable(false)
        await #expect(throws: (any Error).self) { try await data.adjustQuantity(id: part.id, delta: 100) }
        await #expect(throws: (any Error).self) { try await data.addComponent(partForm("2k")) }
        await #expect(throws: (any Error).self) { try await data.deleteComponent(id: part.id) }
        folder.setWritable(true)

        #expect(try await data.adjustQuantity(id: part.id, delta: 100).quantity == 105)
        #expect(try await folder.open().components().map(\.quantity) == [105])
    }

    @Test func dataFolderCanBeOverridden() {
        #expect(LocalDataStore.directory(environment: ["PEDALWORKSHOP_DATA_DIR": "/x/y"]).path == "/x/y")
        #expect(LocalDataStore.directory(environment: [:]).lastPathComponent == "PedalWorkshop")
    }

    @Test func listingsFromOlderVersionsLoad() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        try folder.write("""
        [{"id": 1, "supplier_id": 2, "component_id": 3, "sku": "S", "title": "T", "price": 0.5,
          "currency": "USD", "in_stock": true, "last_checked": ""}]
        """, to: "supplier_listings")
        #expect(try await folder.open().supplierListings().first?.minQuantity == nil)
        #expect(try await folder.open().supplierListings().count == 1)
    }
}

@Suite struct ReferenceTests {

    @Test func newProjectNeverAdoptsOldRows() async throws {
        let folder = try Folder(empty: false)
        defer { folder.remove() }
        let rows = try await folder.open().bomItems().count
        try folder.delete("projects")

        let data = folder.open()
        let project = try await data.addProject(ProjectForm(name: "New"))
        #expect(try await data.fetchBOMItems(projectId: project.id).isEmpty)
        #expect(try await data.bomItems().count == rows)
    }

    @Test func newClientNeverAdoptsOldJobs() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let alice = try await folder.open().addClient(named("Alice"))
        _ = try await folder.open().addJob(JobForm(), for: alice.id)
        try folder.delete("clients")

        let bob = try await folder.open().addClient(named("Bob"))
        #expect(bob.id != alice.id)
    }

    @Test func deletingAPartRemovesItsPricesAndLinks() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let data = folder.open()
        let project = try await data.addProject(ProjectForm(name: "P"))
        let part = try await data.addComponent(partForm("1k"))
        _ = try await data.addBOMItem(rowForm("1k", link: part), projectId: project.id)
        _ = try await data.saveSupplierListing(result: result(price: 1), supplierId: 2, componentId: part.id)

        try await data.deleteComponent(id: part.id)
        #expect(try await data.supplierListings().isEmpty)
        #expect(try await data.bomItems().map(\.componentId) == [nil])
    }

    @Test func deletingAProjectKeepsItsJobsWithoutTheLink() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let data = folder.open()
        let project = try await data.addProject(ProjectForm(name: "P"))
        _ = try await data.addBOMItem(rowForm("1k"), projectId: project.id)
        var form = JobForm()
        form.projectId = project.id
        _ = try await data.addJob(form, for: data.addClient(named("C")).id)

        try await data.deleteProject(id: project.id)
        #expect(try await data.bomItems().isEmpty)
        #expect(try await data.jobs().map(\.projectId) == [nil])
        await #expect(throws: DataError.self) { try await data.addBOMItem(rowForm("1k"), projectId: project.id) }
    }

    @Test func deleteStopsBeforeWritingWhenALinkedFileIsUnreadable() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let part = try await folder.open().addComponent(partForm("1k"))
        try folder.write("[{", to: "bom_items")
        let data = folder.open()
        await #expect(throws: DataError.self) { try await data.deleteComponent(id: part.id) }
        #expect(try await data.components().count == 1)
    }

    @Test func halfFinishedClientDeleteIsHarmless() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let data = folder.open()
        let client = try await data.addClient(named("A"))
        _ = try await data.addJob(JobForm(), for: client.id)
        func lockJobs(_ locked: Bool) throws {
            try FileManager.default.setAttributes([.immutable: locked], ofItemAtPath: folder.file("jobs").path)
        }
        try lockJobs(true)
        await #expect(throws: (any Error).self) { try await data.deleteClient(id: client.id) }
        try lockJobs(false)
        // The leftover job must not attach itself to the next client.
        #expect(try await folder.open().jobs().count == 1)
        #expect(try await folder.open().addClient(named("B")).id != client.id)
    }

    @Test func changedPartUnlinksRowsThatWantedTheOldValue() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let data = folder.open()
        let project = try await data.addProject(ProjectForm(name: "P"))
        var part = try await data.addComponent(partForm("10k"))
        _ = try await data.addBOMItem(rowForm("10k", link: part), projectId: project.id)
        _ = try await data.addBOMItem(rowForm("9k1", link: part), projectId: project.id)   // a substitute

        part.value = "10k 1%"
        _ = try await data.updateComponent(part)
        #expect(try await data.bomItems().map(\.componentId) == [part.id, part.id])
        part.value = "10k"
        _ = try await data.updateComponent(part)
        part.value = "47k"
        _ = try await data.updateComponent(part)
        #expect(try await data.bomItems().map(\.componentId) == [nil, part.id])
    }

    @Test func addingATaperKeepsTheLink() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let data = folder.open()
        let project = try await data.addProject(ProjectForm(name: "P"))
        var pot = try await data.addComponent(partForm("100k", quantity: 5, category: "potentiometer"))
        var form = rowForm("100k", link: pot)
        form.category = "potentiometer"
        _ = try await data.addBOMItem(form, projectId: project.id)

        for (value, link) in [("B100K", pot.id), ("A100K", pot.id), ("A50K", nil)] as [(String, Int?)] {
            pot.value = value
            _ = try await data.updateComponent(pot)
            #expect(try await data.bomItems().map(\.componentId) == [link], "\(value)")
        }
    }

    @Test @MainActor func unreadableClientsAreNotShownAsNone() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        try folder.write("[{", to: "clients")
        let store = WorkshopStore(store: folder.open())
        await store.loadAll()
        #expect(!store.clientsLoaded)
        #expect(store.jobsLoaded)

        try folder.write("[]", to: "clients")
        await store.refresh()
        #expect(store.clientsLoaded)
    }

    @Test func dueDateMustBeAWholeDate() throws {
        let date = try #require(DueDate.date(from: "2026-12-01"))
        #expect(DueDate.text(from: date) == "2026-12-01")
        for text in ["", "Friday", "2026-12-01 morning", "2026-12-01 or 2026-12-08", "2026-02-31"] {
            #expect(DueDate.date(from: text) == nil, "\(text)")
        }
    }

    @Test func unpricedResultIsNotSaved() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let data = folder.open()
        let part = try await data.addComponent(partForm("1k"))
        await #expect(throws: DataError.self) {
            try await data.saveSupplierListing(result: result(price: nil), supplierId: 2, componentId: part.id)
        }
        #expect(try await data.supplierListings().isEmpty)
    }
}

@Suite struct QuantityTests {

    @Test func quantityStaysInRange() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let data = folder.open()
        let part = try await data.addComponent(partForm("1k", quantity: 99_000))
        await #expect(throws: DataError.self) { try await data.adjustQuantity(id: part.id, delta: 1_000) }
        await #expect(throws: DataError.self) { try await data.adjustQuantity(id: part.id, delta: .max) }
        await #expect(throws: DataError.self) { try await data.addComponent(partForm("2k", quantity: .max)) }
        #expect(try await data.components().map(\.quantity) == [99_000])
        #expect(try await data.adjustQuantity(id: part.id, delta: .min).quantity == 0)
    }

    @Test func hugeQuantityInAFileCanBeEditedDown() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        var part = try await folder.open().addComponent(partForm("1k", quantity: 777))
        try folder.write(folder.read("components").replacingOccurrences(of: "777", with: "\(Int.max)"), to: "components")
        let data = folder.open()
        await #expect(throws: DataError.self) { try await data.adjustQuantity(id: part.id, delta: 1) }
        part.quantity = 5
        #expect(try await data.updateComponent(part).quantity == 5)
    }

    @Test func editFormKeepsStockAddedMeanwhile() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let data = folder.open()
        let part = try await data.addComponent(partForm("1k", quantity: 5))
        var form = ComponentForm(from: part)
        let current = try await data.adjustQuantity(id: part.id, delta: 100)
        form.location = "Bin 2"
        #expect(form.applied(to: current).quantity == 105)
        form.quantity = 4
        #expect(form.applied(to: current).quantity == 104)
    }

    @Test func editFormDropsDetailsOfTheOldPart() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        var part = try await folder.open().addComponent(partForm("100"))
        part.valueNumeric = 100
        part.subcategory = "metal_film"
        var form = ComponentForm(from: part)
        #expect(form.applied(to: part) == part)
        form.category = "capacitor"
        form.value = "100nF"
        #expect(form.applied(to: part).valueNumeric == nil)
        #expect(form.applied(to: part).subcategory == nil)
    }
}

@MainActor @Suite struct WorkshopStoreTests {

    @Test func oneBadFileDoesNotHideTheRest() async throws {
        let folder = try Folder(empty: false)
        defer { folder.remove() }
        _ = await folder.open().snapshot()
        try folder.write("[{", to: "clients")

        let store = WorkshopStore(store: folder.open())
        await store.loadAll()
        #expect(!store.components.isEmpty && store.summary != nil)
        #expect(store.error?.contains("clients.json") == true)

        try folder.write("[]", to: "clients")
        await store.refresh()
        #expect(store.error == nil)
    }

    @Test func savedPartIsNotReportedAsFailedWhenProjectsAreBroken() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        try folder.write("[{", to: "projects")
        let store = WorkshopStore(store: folder.open())
        try await store.addComponent(partForm("1k"))
        #expect(store.components.count == 1)
        #expect(store.error == nil)
    }

    @Test func refreshReadsEditedFiles() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let store = WorkshopStore(store: folder.open())
        try await store.addComponent(partForm("1k", quantity: 305))
        try folder.write(folder.read("components").replacingOccurrences(of: "305", with: "777"), to: "components")
        await store.refresh()
        #expect(store.components.first?.quantity == 777)
    }

    @Test func overlappingLoadsNeverShowOldStock() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let store = WorkshopStore(store: folder.open())
        let part = try await store.addComponent(partForm("1k"))
        let tasks = (0..<200).map { i in
            Task {
                if i.isMultiple(of: 2) { await store.refresh() }
                else { await store.perform { try await store.adjustQuantity(component: part, delta: 1) } }
            }
        }
        for task in tasks { await task.value }
        #expect(store.error == nil)
        #expect(store.components.map(\.quantity) == [100])
        #expect(!store.isLoading)
    }

    @Test func performReportsTheErrorAndASuccessKeepsIt() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let store = WorkshopStore(store: folder.open())
        let part = try await store.addComponent(partForm("1k"))
        await store.perform { try await store.adjustQuantity(component: part, delta: .max) }
        #expect(store.error != nil)
        await store.perform { try await store.adjustQuantity(component: part, delta: 1) }
        await store.loadAll()
        #expect(store.error != nil)
    }

    @Test func filterNeverHidesANewPartOrStrandsTheList() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let store = WorkshopStore(store: folder.open())
        let jack = try await store.addComponent(partForm("mono", category: "jack"))
        store.componentCategory = "jack"
        let resistor = try await store.addComponent(partForm("1k"))
        #expect(store.filteredComponents.contains(resistor))
        store.componentCategory = "jack"
        try await store.deleteComponent(jack)
        #expect(store.componentCategory == "")
    }

    @Test func deletingAPartClearsItsBestPrice() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let store = WorkshopStore(store: folder.open())
        await store.loadAll()
        let part = try await store.addComponent(partForm("1k"))
        try await store.saveSupplierListing(result(price: 0.5), for: part)
        #expect(store.cheapestListing(for: part)?.price == 0.5)
        try await store.deleteComponent(part)
        #expect(store.supplierListings.isEmpty)
        #expect(store.cheapestListing(for: part) == nil)
    }

    @Test func jobFormKeepsEveryField() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let store = WorkshopStore(store: folder.open())
        let client = try await store.addClient(named("C"))
        var form = JobForm()
        form.title = "Fuzz"; form.quote = 120; form.deposit = 20; form.dueDate = "2026-01-31"; form.notes = "n"
        let job = try await store.addJob(form, for: client)
        #expect(JobForm(from: job).applied(to: job) == job)
    }
}
