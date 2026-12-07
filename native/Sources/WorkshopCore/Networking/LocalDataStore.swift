// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import Foundation

// MARK: – LocalDataStore
//
// All app data, as plain JSON files in one folder (normally
// ~/Library/Application Support/PedalWorkshop/) that are easy to back up and
// edit by hand. After editing a file while the app is open, choose Refresh
// before changing anything in the app, or the app overwrites the edit.
//
// Rules that protect the user's data:
//   • A user file that can't be read is left untouched. Its collection stays
//     unloaded, so every write to it fails until the file is repaired.
//   • Sample data is written only when the folder holds no user file at all.
//   • Changes go to disk first and to the cache after, so a failed save can
//     be retried without counting twice.
//   • New ids skip ids that other files still refer to, so leftover rows
//     never attach themselves to a new record.

public actor LocalDataStore {

    public static let shared = LocalDataStore(directory: defaultDirectory)

    /// PEDALWORKSHOP_DATA_DIR replaces the data folder during development.
    private static var defaultDirectory: URL {
        directory(environment: ProcessInfo.processInfo.environment)
    }

    static func directory(environment: [String: String]) -> URL {
        if let path = environment["PEDALWORKSHOP_DATA_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        return URL.applicationSupportDirectory.appendingPathComponent("PedalWorkshop", isDirectory: true)
    }

    /// The folder that holds the JSON files.
    public nonisolated let dataDirectory: URL

    init(directory: URL) {
        dataDirectory = directory
        // If this fails, the first load reports it.
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: – Cache (nil = not loaded)

    private var _components:       [Component]?
    private var _suppliers:        [Supplier]?
    private var _projects:         [Project]?
    private var _bomItems:         [BOMItem]?
    private var _schematics:       [Schematic]?
    private var _supplierListings: [SupplierListing]?
    private var _clients:          [Client]?
    private var _jobs:             [Job]?

    // MARK: – Snapshot

    /// Every collection at one moment. A collection that can't be read is nil
    /// and described in `failures`.
    struct Snapshot: Sendable {
        /// Higher is newer.
        let version: Int
        var components:       [Component]?
        var projects:         [Project]?
        var bomItems:         [BOMItem]?
        var suppliers:        [Supplier]?
        var schematics:       [Schematic]?
        var supplierListings: [SupplierListing]?
        var clients:          [Client]?
        var jobs:             [Job]?
        var failures:         [String] = []
    }

    private var snapshotVersion = 0

    /// `reload` reads the files again instead of using the cache.
    func snapshot(reload: Bool = false) -> Snapshot {
        if reload {
            _components = nil; _suppliers = nil; _projects = nil; _bomItems = nil
            _schematics = nil; _supplierListings = nil; _clients = nil; _jobs = nil
        }
        snapshotVersion += 1
        var result = Snapshot(version: snapshotVersion)
        func attempt<T>(_ load: () throws -> [T]) -> [T]? {
            do { return try load() } catch {
                let message = error.localizedDescription
                if !result.failures.contains(message) { result.failures.append(message) }
                return nil
            }
        }
        result.components       = attempt(components)
        result.projects         = attempt(projects)
        result.bomItems         = attempt(bomItems)
        result.suppliers        = attempt(suppliers)
        result.schematics       = attempt(schematics)
        result.supplierListings = attempt(supplierListings)
        result.clients          = attempt(clients)
        result.jobs             = attempt(jobs)
        return result
    }

    // MARK: – Reading and writing files

    private let decoder = JSONDecoder()

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    private let iso8601 = ISO8601DateFormatter()
    private func now() -> String { iso8601.string(from: Date()) }

    private func dataURL(_ name: String) -> URL {
        dataDirectory.appendingPathComponent("\(name).json")
    }

    private static let userFiles = ["components", "projects", "bom_items", "clients", "jobs", "supplier_listings"]

    /// Loads a user-owned file. A missing file means an empty collection.
    private func loadUserFile<T: Decodable & Sendable>(_ name: String) throws -> [T] {
        try seedOnFirstLaunch()
        do {
            return try decoder.decode([T].self, from: Data(contentsOf: dataURL(name)))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            throw unreadable(name, error)
        }
    }

    private func seedOnFirstLaunch() throws {
        let isFirstLaunch = !Self.userFiles.contains {
            FileManager.default.fileExists(atPath: dataURL($0).path)
        }
        guard isFirstLaunch else { return }
        let parts  = try decoder.decode([Component].self, from: Data(contentsOf: seedURL("components")))
        let sample = try decoder.decode(ProjectBundle.self, from: Data(contentsOf: seedURL("projects")))
        try save(parts, name: "components")
        try save(sample.bomItems, name: "bom_items")
        try save(sample.projects, name: "projects")
    }

    /// Loads a file the app never edits. A newer seed in the app bundle
    /// replaces it, except an empty one: the published schematic index is
    /// empty, and the user's generated index must survive an update.
    private func loadBundledFile<T: Decodable & Sendable>(_ name: String) throws -> [T] {
        let file = dataURL(name)
        let seedFile = try seedURL(name)
        let seedData = try Data(contentsOf: seedFile)
        let seed = try decoder.decode([T].self, from: seedData)

        if !FileManager.default.fileExists(atPath: file.path) || (!seed.isEmpty && isNewer(seedFile, than: file)) {
            try seedData.write(to: file, options: .atomic)
            return seed
        }
        do {
            return try decoder.decode([T].self, from: Data(contentsOf: file))
        } catch {
            if !seed.isEmpty { return seed }
            throw unreadable(name, error)
        }
    }

    private func seedURL(_ name: String) throws -> URL {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json") else {
            throw DataError.missingResource(name)
        }
        return url
    }

    private func isNewer(_ a: URL, than b: URL) -> Bool {
        func date(_ url: URL) -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        }
        guard let a = date(a), let b = date(b) else { return false }
        return a > b
    }

    private func unreadable(_ name: String, _ error: Error) -> DataError {
        // Older versions moved a bad file aside under this name.
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dataDirectory.path)) ?? []
        let earlierCopy = files.filter { $0.hasPrefix("\(name).corrupt-") }.min()
        return .unreadable(file: dataURL(name).path, reason: Self.describe(error), earlierCopy: earlierCopy)
    }

    /// Says where in the file the problem is, for someone repairing it by hand.
    private static func describe(_ error: Error) -> String {
        let context: DecodingError.Context
        switch error {
        case DecodingError.typeMismatch(_, let c), DecodingError.valueNotFound(_, let c),
             DecodingError.keyNotFound(_, let c), DecodingError.dataCorrupted(let c):
            context = c
        default:
            return error.localizedDescription
        }
        let place = context.codingPath
            .map { $0.intValue.map { "entry \($0 + 1)" } ?? $0.stringValue }
            .joined(separator: ", ")
        return place.isEmpty ? context.debugDescription : "\(place): \(context.debugDescription)"
    }

    private func save<T: Encodable>(_ value: T, name: String) throws {
        try encoder.encode(value).write(to: dataURL(name), options: .atomic)
    }

    /// `alsoUsed` holds ids that other collections still refer to.
    private func nextId(_ items: [some Identifiable<Int>], alsoUsed: [Int] = []) -> Int {
        ((items.map(\.id) + alsoUsed).max() ?? 0) + 1
    }

    private func index(of id: Int, in items: [some Identifiable<Int>]) throws -> Int {
        guard let i = items.firstIndex(where: { $0.id == id }) else { throw DataError.notFound }
        return i
    }

    /// Refuses quantities above the limit. A larger number already in the
    /// file may stay, so the rest of that record can still be edited.
    private func checkedQuantity(_ quantity: Int, current: Int = 0) throws -> Int {
        guard quantity <= max(Component.maxQuantity, current) else { throw DataError.quantityTooLarge }
        return max(0, quantity)
    }

    // MARK: – Clients and jobs

    func clients() throws -> [Client] {
        if let cached = _clients { return cached }
        let loaded: [Client] = try loadUserFile("clients")
        _clients = loaded
        return loaded
    }

    func jobs() throws -> [Job] {
        if let cached = _jobs { return cached }
        let loaded: [Job] = try loadUserFile("jobs")
        _jobs = loaded
        return loaded
    }

    private func store(_ all: [Client]) throws { try save(all, name: "clients"); _clients = all }
    private func store(_ all: [Job]) throws { try save(all, name: "jobs"); _jobs = all }

    public func addClient(_ form: ClientForm) throws -> Client {
        let all = try clients()
        let ts = now()
        let new = Client(id: nextId(all, alsoUsed: try jobs().map(\.clientId)), name: form.name,
                         email: form.email.nilIfEmpty, phone: form.phone.nilIfEmpty,
                         notes: form.notes.nilIfEmpty, createdAt: ts, updatedAt: ts)
        try store(all + [new])
        return new
    }

    public func updateClient(_ client: Client) throws -> Client {
        var all = try clients()
        let i = try index(of: client.id, in: all)
        all[i] = client
        all[i].updatedAt = now()
        try store(all)
        return all[i]
    }

    /// Deletes a client and their jobs. The client goes first: if the second
    /// write fails, the jobs are left over but nothing else is lost.
    public func deleteClient(id: Int) throws {
        let remaining = try clients().filter { $0.id != id }
        let remainingJobs = try jobs().filter { $0.clientId != id }
        try store(remaining)
        try store(remainingJobs)
    }

    public func addJob(_ form: JobForm, for clientId: Int) throws -> Job {
        _ = try index(of: clientId, in: clients())
        let all = try jobs()
        let ts = now()
        let new = Job(id: nextId(all), clientId: clientId,
                      projectId: try existingProject(form.projectId),
                      kind: form.kind, title: form.title, status: form.status,
                      quote: form.quote, deposit: form.deposit,
                      dueDate: form.dueDate.nilIfEmpty, notes: form.notes.nilIfEmpty,
                      createdAt: ts, updatedAt: ts)
        try store(all + [new])
        return new
    }

    public func updateJob(_ job: Job) throws -> Job {
        var all = try jobs()
        let i = try index(of: job.id, in: all)
        var updated = job
        // An unchanged link is kept even if its project is missing, because
        // the user may still restore projects.json.
        if job.projectId != all[i].projectId { updated.projectId = try existingProject(job.projectId) }
        updated.updatedAt = now()
        all[i] = updated
        try store(all)
        return updated
    }

    public func deleteJob(id: Int) throws {
        try store(try jobs().filter { $0.id != id })
    }

    // MARK: – Components

    func components() throws -> [Component] {
        if let cached = _components { return cached }
        let loaded: [Component] = try loadUserFile("components")
        _components = loaded
        return loaded
    }

    private func store(_ all: [Component]) throws { try save(all, name: "components"); _components = all }

    private func existingComponent(_ id: Int?) throws -> Int? {
        guard let id else { return nil }
        return try components().contains { $0.id == id } ? id : nil
    }

    public func addComponent(_ form: ComponentForm) throws -> Component {
        let all = try components()
        let referenced = try bomItems().compactMap(\.componentId) + supplierListings().compactMap(\.componentId)
        let ts = now()
        let new = Component(
            id:           nextId(all, alsoUsed: referenced),
            category:     form.category,
            subcategory:  form.subcategory.nilIfEmpty,
            value:        form.value,
            valueNumeric: nil,
            valueUnit:    form.valueUnit.nilIfEmpty,
            package:      form.package.nilIfEmpty,
            description:  form.description.nilIfEmpty,
            manufacturer: form.manufacturer.nilIfEmpty,
            mpn:          form.mpn.nilIfEmpty,
            quantity:     try checkedQuantity(form.quantity),
            minQuantity:  max(0, form.minQuantity),
            location:     form.location.nilIfEmpty,
            notes:        form.notes.nilIfEmpty,
            createdAt:    ts,
            updatedAt:    ts
        )
        try store(all + [new])
        return new
    }

    public func updateComponent(_ component: Component) throws -> Component {
        var all = try components()
        let i = try index(of: component.id, in: all)
        var updated = component
        updated.quantity = try checkedQuantity(component.quantity, current: all[i].quantity)
        updated.updatedAt = now()
        // Before the component is saved: a row without a link still matches by
        // value, but a row linked to the wrong part counts the wrong stock.
        try unlinkRows(from: all[i], to: updated)
        all[i] = updated
        try store(all)
        return updated
    }

    /// When a 10k part becomes a 47k part, rows that asked for 10k must not
    /// follow it. Renamed parts, pots that only gain a taper, and deliberate
    /// substitutes stay linked.
    private func unlinkRows(from old: Component, to new: Component) throws {
        let (oldKey, newKey) = (old.partKey, new.partKey)
        guard oldKey.isNumeric, oldKey != newKey,
              newKey.isNumeric || newKey.category != oldKey.category else { return }
        var rows = try bomItems()
        var changed = false
        for i in rows.indices where rows[i].componentId == old.id {
            let wanted = PartKey(category: rows[i].category, value: rows[i].value)
            guard oldKey.satisfies(wanted), !newKey.satisfies(wanted) else { continue }
            rows[i].componentId = nil
            changed = true
        }
        if changed { try store(rows) }
    }

    /// Deletes a part with its saved prices, and unlinks parts-list rows.
    /// Everything is read first, so an unreadable file stops the delete. After
    /// the part itself is gone a failed clean-up is harmless: a link to a
    /// missing part counts as no link, and its id is not used again.
    public func deleteComponent(id: Int) throws {
        var all = try components()
        all.remove(at: try index(of: id, in: all))
        var rows = try bomItems()
        let listings = try supplierListings()
        try store(all)

        if rows.contains(where: { $0.componentId == id }) {
            for i in rows.indices where rows[i].componentId == id { rows[i].componentId = nil }
            try? store(rows)
        }
        if listings.contains(where: { $0.componentId == id }) {
            try? store(listings.filter { $0.componentId != id })
        }
    }

    /// Adds `delta` pieces, or removes them if negative. Stock stops at 0.
    public func adjustQuantity(id: Int, delta: Int) throws -> Component {
        var all = try components()
        let i = try index(of: id, in: all)
        let (total, overflow) = all[i].quantity.addingReportingOverflow(delta)
        if overflow { throw DataError.quantityTooLarge }
        // Removing pieces is always allowed, even from a number above the limit.
        all[i].quantity  = delta > 0 ? try checkedQuantity(total) : max(0, total)
        all[i].updatedAt = now()
        try store(all)
        return all[i]
    }

    // MARK: – Projects

    func projects() throws -> [Project] {
        if let cached = _projects { return cached }
        let loaded: [Project] = try loadUserFile("projects")
        _projects = loaded
        return loaded
    }

    private func store(_ all: [Project]) throws { try save(all, name: "projects"); _projects = all }

    private func existingProject(_ id: Int?) throws -> Int? {
        guard let id else { return nil }
        return try projects().contains { $0.id == id } ? id : nil
    }

    private func makeSlug(_ name: String) -> String {
        name.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
    }

    public func addProject(_ form: ProjectForm) throws -> Project {
        let all = try projects()
        let referenced = try bomItems().map(\.projectId) + jobs().compactMap(\.projectId)
        let ts = now()
        let new = Project(
            id:          nextId(all, alsoUsed: referenced),
            name:        form.name,
            slug:        makeSlug(form.name),
            effectType:  form.effectType.nilIfEmpty,
            status:      form.status,
            description: form.description.nilIfEmpty,
            notes:       form.notes.nilIfEmpty,
            schematicId: nil,
            createdAt:   ts,
            updatedAt:   ts
        )
        try store(all + [new])
        return new
    }

    public func updateProject(_ project: Project) throws -> Project {
        var all = try projects()
        let i = try index(of: project.id, in: all)
        all[i] = project
        all[i].updatedAt = now()
        try store(all)
        return all[i]
    }

    /// Deletes a project and its parts list. Client jobs are kept without the
    /// project link. Same order as `deleteComponent`, for the same reason.
    public func deleteProject(id: Int) throws {
        var all = try projects()
        all.remove(at: try index(of: id, in: all))
        let rows = try bomItems()
        var linkedJobs = try jobs()
        try store(all)

        if rows.contains(where: { $0.projectId == id }) {
            try? store(rows.filter { $0.projectId != id })
        }
        if linkedJobs.contains(where: { $0.projectId == id }) {
            for i in linkedJobs.indices where linkedJobs[i].projectId == id { linkedJobs[i].projectId = nil }
            try? store(linkedJobs)
        }
    }

    // MARK: – Parts lists (BOM)

    func bomItems() throws -> [BOMItem] {
        if let cached = _bomItems { return cached }
        let loaded: [BOMItem] = try loadUserFile("bom_items")
        _bomItems = loaded
        return loaded
    }

    private func store(_ all: [BOMItem]) throws { try save(all, name: "bom_items"); _bomItems = all }

    public func fetchBOMItems(projectId: Int) throws -> [BOMItem] {
        try bomItems().filter { $0.projectId == projectId }
    }

    public func addBOMItem(_ form: BOMItemForm, projectId: Int) throws -> BOMItem {
        _ = try index(of: projectId, in: projects())
        let all = try bomItems()
        let new = BOMItem(
            id:          nextId(all),
            projectId:   projectId,
            componentId: try existingComponent(form.savedComponentId),
            reference:   form.reference.nilIfEmpty,
            category:    form.category,
            value:       form.value,
            quantity:    try checkedQuantity(form.quantity),
            notes:       form.notes.nilIfEmpty,
            isOptional:  form.isOptional ? 1 : 0,
            createdAt:   now()
        )
        try store(all + [new])
        return new
    }

    public func updateBOMItem(_ item: BOMItem) throws -> BOMItem {
        var all = try bomItems()
        let i = try index(of: item.id, in: all)
        var updated = item
        updated.quantity = try checkedQuantity(item.quantity, current: all[i].quantity)
        // As in updateJob, an unchanged link is left alone.
        if item.componentId != all[i].componentId {
            updated.componentId = try existingComponent(item.componentId)
        }
        all[i] = updated
        try store(all)
        return updated
    }

    public func deleteBOMItem(id: Int) throws {
        var all = try bomItems()
        all.remove(at: try index(of: id, in: all))
        try store(all)
    }

    // MARK: – Suppliers and schematics (read-only)

    /// To add a supplier, edit Resources/suppliers.json. Live search also
    /// needs an adapter in SupplierSearch.swift.
    func suppliers() throws -> [Supplier] {
        if let cached = _suppliers { return cached }
        let loaded: [Supplier] = try loadBundledFile("suppliers")
        _suppliers = loaded
        return loaded
    }

    /// Written by pipeline/tools/generate_native_index.py.
    func schematics() throws -> [Schematic] {
        if let cached = _schematics { return cached }
        let loaded: [Schematic] = try loadBundledFile("schematics")
        _schematics = loaded
        return loaded
    }

    // MARK: – Saved prices

    func supplierListings() throws -> [SupplierListing] {
        if let cached = _supplierListings { return cached }
        let loaded: [SupplierListing] = try loadUserFile("supplier_listings")
        _supplierListings = loaded
        return loaded
    }

    private func store(_ all: [SupplierListing]) throws {
        try save(all, name: "supplier_listings")
        _supplierListings = all
    }

    /// Saves a search result for a component. The same supplier and SKU is
    /// refreshed instead of added again.
    public func saveSupplierListing(
        result: SupplierSearchResult,
        supplierId: Int,
        componentId: Int
    ) throws -> SupplierListing {
        guard let price = result.price, price > 0 else { throw DataError.noPrice }
        _ = try index(of: componentId, in: components())
        var all = try supplierListings()
        let existing = all.firstIndex {
            $0.supplierId == supplierId && $0.componentId == componentId && $0.sku == result.sku
        }
        let listing = SupplierListing(
            id:          existing.map { all[$0].id } ?? nextId(all),
            supplierId:  supplierId,
            componentId: componentId,
            sku:         result.sku,
            title:       result.title,
            price:       price,
            currency:    result.currency,
            inStock:     result.inStock,
            url:         result.url?.absoluteString,
            lastChecked: now(),
            minQuantity: result.minQuantity
        )
        if let existing { all[existing] = listing } else { all.append(listing) }
        try store(all)
        return listing
    }

    public func deleteSupplierListing(id: Int) throws {
        try store(try supplierListings().filter { $0.id != id })
    }
}

// MARK: – Errors

public enum DataError: LocalizedError, Sendable {
    case missingResource(String)
    case notFound
    case quantityTooLarge
    case noPrice
    case unknownSupplier(String)
    case unreadable(file: String, reason: String, earlierCopy: String?)

    public var errorDescription: String? {
        switch self {
        case .missingResource(let name):
            return "\(name).json is missing from the app. Reinstall or rebuild the app."
        case .notFound:
            return "This item no longer exists. It may have been deleted."
        case .quantityTooLarge:
            return "The quantity can't be more than \(Component.maxQuantity.formatted())."
        case .noPrice:
            return "This result has no price, so it can't be saved."
        case .unknownSupplier(let name):
            return "\(name) is not in the supplier list, so the price was not saved."
        case .unreadable(let file, let reason, let earlierCopy):
            var text = "\((file as NSString).lastPathComponent) could not be read (\(reason)). "
                + "The file was left unchanged and can't be edited in the app until it is repaired. "
                + "Repair it, then choose Refresh. Location: \(file)"
            if let earlierCopy { text += " An earlier copy is in the same folder: \(earlierCopy)" }
            return text
        }
    }
}

/// The bundled projects.json holds both sample collections in one file.
private struct ProjectBundle: Decodable {
    let projects: [Project]
    let bomItems: [BOMItem]

    enum CodingKeys: String, CodingKey {
        case projects
        case bomItems = "bom_items"
    }
}
