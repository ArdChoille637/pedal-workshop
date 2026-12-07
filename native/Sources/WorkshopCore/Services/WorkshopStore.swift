// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import Foundation

import Observation

// MARK: – WorkshopStore
//
// The state behind every view. Views read it through
// `@Environment(WorkshopStore.self)` and change data only through its methods.
//
// Methods that change data throw. A form sheet catches the error and shows it
// next to the user's input; other views use `perform`, which puts it in
// `error` for the main window's alert.

@Observable
@MainActor
public final class WorkshopStore {

    public static let shared = WorkshopStore()

    private let store: LocalDataStore

    // MARK: – State

    /// Nil until components, projects and parts lists have all loaded.
    public private(set) var summary:    DashboardSummary?
    public private(set) var buildTiers: BuildTiers?

    public private(set) var components:       [Component]       = []
    public private(set) var projects:         [Project]         = []
    /// Parts-list rows of every project.
    public private(set) var bomItems:         [BOMItem]         = []
    public private(set) var suppliers:        [Supplier]        = []
    public private(set) var schematics:       [Schematic]       = []
    public private(set) var supplierListings: [SupplierListing] = []
    public private(set) var clients:          [Client]          = []
    public private(set) var jobs:             [Job]             = []
    /// False when the file could not be read, so an empty list doesn't mean "none".
    public private(set) var clientsLoaded = false
    public private(set) var jobsLoaded    = false

    private var loadsInProgress = 0
    public var isLoading: Bool { loadsInProgress > 0 }

    /// Message for the main window's alert, which sets it back to nil.
    public var error: String?

    // MARK: – Inventory search and filter

    public var componentSearch   = ""
    public var componentCategory = ""

    public var filteredComponents: [Component] {
        components.filter { c in
            (componentCategory.isEmpty || c.category == componentCategory) &&
            (componentSearch.isEmpty   ||
             c.value.localizedCaseInsensitiveContains(componentSearch) ||
             (c.description?.localizedCaseInsensitiveContains(componentSearch) ?? false) ||
             c.category.localizedCaseInsensitiveContains(componentSearch) ||
             (c.mpn?.localizedCaseInsensitiveContains(componentSearch) ?? false))
        }
    }

    public var lowStockComponents: [Component] { components.filter(\.isLowStock) }

    public var componentCategories: [String] {
        Array(Set(components.map(\.category))).sorted()
    }

    // MARK: – Initialisation

    private init() {
        store = .shared
        KeychainHelper.migrateFromDefaults(key: Self.mouserKeyName)
        // If the keychain can't answer, assume a key: a search then reports the real problem.
        hasMouserKey = (try? KeychainHelper.exists(Self.mouserKeyName)) ?? true
    }

    /// For tests: its own data folder, and no keychain access.
    init(store: LocalDataStore) {
        self.store = store
        hasMouserKey = false
    }

    /// The folder that holds the data files.
    public var dataDirectory: URL { store.dataDirectory }

    // MARK: – Loading

    private var hasLoaded = false
    /// The load problems last put in `error`, so a later good load can clear
    /// them without hiding a different error.
    private var loadError: String?

    /// Loads everything once. For views' `.task`.
    public func loadIfNeeded() async {
        if !hasLoaded { await loadAll() }
    }

    /// Loads every collection. One unreadable file doesn't affect the others;
    /// `error` then lists what failed.
    public func loadAll() async { await load(reload: false) }

    /// Reads the files again, picking up edits made outside the app.
    public func refresh() async { await load(reload: true) }

    private func load(reload: Bool) async {
        loadsInProgress += 1
        defer { loadsInProgress -= 1 }
        let snapshot = await store.snapshot(reload: reload)
        apply(snapshot)
        hasLoaded = true
        if error == loadError { error = nil }
        loadError = snapshot.failures.isEmpty ? nil : snapshot.failures.joined(separator: "\n\n")
        if let loadError { error = loadError }
    }

    private var appliedVersion = 0

    /// Shows the data layer's state. Snapshots can arrive out of order, so an
    /// older one never replaces a newer one. A collection that failed to load
    /// keeps what was shown before.
    private func apply(_ new: LocalDataStore.Snapshot) {
        guard new.version > appliedVersion else { return }
        appliedVersion = new.version

        // Unchanged collections are not assigned, so their views don't redraw.
        func update<T: Equatable>(_ path: ReferenceWritableKeyPath<WorkshopStore, [T]>, _ value: [T]?) {
            if let value, value != self[keyPath: path] { self[keyPath: path] = value }
        }
        update(\.components, new.components)
        update(\.projects, new.projects)
        update(\.bomItems, new.bomItems)
        update(\.suppliers, new.suppliers)
        update(\.schematics, new.schematics)
        update(\.supplierListings, new.supplierListings)
        update(\.clients, new.clients)
        update(\.jobs, new.jobs)
        clientsLoaded = new.clients != nil
        jobsLoaded = new.jobs != nil

        bestListings = Dictionary(grouping: supplierListings, by: \.componentId)
            .compactMapValues { BuildAnalyzer.cheapest($0) }
        // The last part of the filtered category may be gone.
        if !componentCategory.isEmpty, !components.contains(where: { $0.category == componentCategory }) {
            componentCategory = ""
        }

        if new.components != nil, new.projects != nil, new.bomItems != nil {
            let tiers = BuildAnalyzer.analyze(projects: projects, bomItems: bomItems, components: components)
            buildTiers = tiers
            summary = BuildAnalyzer.summary(components: components, projects: projects, tiers: tiers)
        } else {
            buildTiers = nil
            summary = nil
        }
    }

    // MARK: – Changing data

    /// Runs a change and puts any error in `error`.
    public func perform(_ work: @MainActor () async throws -> Void) async {
        do { try await work() } catch { self.error = error.localizedDescription }
    }

    /// Runs one change in the data layer, then shows the result. Also after a
    /// failure, because a two-file delete may have done its first half.
    private func change<T: Sendable>(_ work: (LocalDataStore) async throws -> T) async throws -> T {
        do {
            let result = try await work(store)
            apply(await store.snapshot())
            return result
        } catch {
            apply(await store.snapshot())
            throw error
        }
    }

    /// Adds `delta` pieces, or removes them if negative. Stock stops at 0.
    public func adjustQuantity(component: Component, delta: Int) async throws {
        _ = try await change { try await $0.adjustQuantity(id: component.id, delta: delta) }
    }

    @discardableResult
    public func addComponent(_ form: ComponentForm) async throws -> Component {
        let new = try await change { try await $0.addComponent(form) }
        // A part hidden by the filter looks unsaved and gets added twice.
        if !filteredComponents.contains(where: { $0.id == new.id }) {
            componentCategory = ""
            componentSearch = ""
        }
        return new
    }

    public func updateComponent(_ component: Component) async throws {
        _ = try await change { try await $0.updateComponent(component) }
    }

    /// Also deletes the part's saved prices and unlinks parts-list rows.
    public func deleteComponent(_ component: Component) async throws {
        try await change { try await $0.deleteComponent(id: component.id) }
    }

    @discardableResult
    public func addProject(_ form: ProjectForm) async throws -> Project {
        try await change { try await $0.addProject(form) }
    }

    public func updateProject(_ project: Project) async throws {
        _ = try await change { try await $0.updateProject(project) }
    }

    /// Also deletes the project's parts list. Client jobs are kept without the link.
    public func deleteProject(_ project: Project) async throws {
        try await change { try await $0.deleteProject(id: project.id) }
    }

    @discardableResult
    public func addClient(_ form: ClientForm) async throws -> Client {
        try await change { try await $0.addClient(form) }
    }

    public func updateClient(_ client: Client) async throws {
        _ = try await change { try await $0.updateClient(client) }
    }

    /// Also deletes the client's jobs.
    public func deleteClient(_ client: Client) async throws {
        try await change { try await $0.deleteClient(id: client.id) }
    }

    @discardableResult
    public func addJob(_ form: JobForm, for client: Client) async throws -> Job {
        try await change { try await $0.addJob(form, for: client.id) }
    }

    public func updateJob(_ job: Job) async throws {
        _ = try await change { try await $0.updateJob(job) }
    }

    public func deleteJob(_ job: Job) async throws {
        try await change { try await $0.deleteJob(id: job.id) }
    }

    public func bomItems(for project: Project) -> [BOMItem] {
        bomItems.filter { $0.projectId == project.id }
    }

    @discardableResult
    public func addBOMItem(_ form: BOMItemForm, to project: Project) async throws -> BOMItem {
        try await change { try await $0.addBOMItem(form, projectId: project.id) }
    }

    public func updateBOMItem(_ item: BOMItem) async throws {
        _ = try await change { try await $0.updateBOMItem(item) }
    }

    public func deleteBOMItem(_ item: BOMItem) async throws {
        try await change { try await $0.deleteBOMItem(id: item.id) }
    }

    // MARK: – Supplier prices

    private static let mouserKeyName = "mouser_api_key"

    /// Whether a Mouser key is stored. Remembered here so views don't ask the
    /// keychain each time they redraw.
    public private(set) var hasMouserKey: Bool

    /// Reads the key from the keychain, which may ask the user for access.
    /// Call it once when a view appears, never in a view's body.
    public func mouserAPIKey() throws -> String? {
        let key = try KeychainHelper.read(Self.mouserKeyName)
        hasMouserKey = key != nil
        return key
    }

    /// Stores the trimmed key; an empty one deletes it. If this throws, the
    /// old key is still stored.
    public func setMouserAPIKey(_ key: String) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            try KeychainHelper.delete(Self.mouserKeyName)
        } else {
            try KeychainHelper.set(key, forKey: Self.mouserKeyName)
        }
        // Otherwise a plain-text key from an old version would come back.
        UserDefaults.standard.removeObject(forKey: Self.mouserKeyName)
        hasMouserKey = !key.isEmpty
    }

    /// Searches Mouser. Without a key the outcome is empty; check `hasMouserKey`.
    public func searchSuppliers(query: String) async -> SupplierSearchOutcome {
        do {
            let key = try mouserAPIKey() ?? ""
            return await SupplierSearchService.shared.searchAll(query: query, mouserKey: key)
        } catch {
            return SupplierSearchOutcome(
                results: [], failures: ["The saved Mouser key could not be read. \(error.localizedDescription)"])
        }
    }

    /// Saves a search result as a price for `component`. Results without a price are refused.
    @discardableResult
    public func saveSupplierListing(
        _ result: SupplierSearchResult, for component: Component
    ) async throws -> SupplierListing {
        guard let supplier = suppliers.first(where: { $0.slug == result.supplierSlug }) else {
            throw DataError.unknownSupplier(result.supplierName)
        }
        return try await change {
            try await $0.saveSupplierListing(result: result, supplierId: supplier.id, componentId: component.id)
        }
    }

    public func deleteSupplierListing(_ listing: SupplierListing) async throws {
        try await change { try await $0.deleteSupplierListing(id: listing.id) }
    }

    public func listingsFor(_ component: Component) -> [SupplierListing] {
        supplierListings.filter { $0.componentId == component.id }
    }

    /// Cheapest listing per component id.
    private var bestListings: [Int?: SupplierListing] = [:]

    /// The cheapest in-stock price at which one piece can be bought.
    public func cheapestListing(for component: Component) -> SupplierListing? {
        bestListings[component.id]
    }
}
