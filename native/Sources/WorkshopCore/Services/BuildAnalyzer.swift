// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import Foundation

// MARK: - BuildAnalyzer

/// Compares parts lists with the inventory. Pure computation, no I/O.
///
/// ``analyze(projects:bomItems:components:)``, ``availability(of:components:)``
/// and ``shoppingList(for:components:listings:)`` share one rule for which
/// stock a row uses (see `StockIndex`), so they always agree.
///
/// | Missing parts | Tier |
/// |------|--------------------|
/// | 0 | ``BuildTiers/ready`` |
/// | 1–3 | ``BuildTiers/arna13`` |
/// | 4 or more | ``BuildTiers/arna4Plus`` |
///
/// Optional rows and the enclosure never count as missing.
public struct BuildAnalyzer: Sendable {

    // MARK: - Build tiers

    /// Sorts projects into tiers. Each project is judged alone against the
    /// whole inventory. Finished projects, and projects with no required
    /// parts listed, are in no tier.
    public static func analyze(
        projects: [Project],
        bomItems: [BOMItem],
        components: [Component]
    ) -> BuildTiers {
        let stock = StockIndex(components)
        let bomByProject = Dictionary(grouping: bomItems, by: \.projectId)
        var ready:  [ProjectBuildStatus] = []
        var arna13: [ProjectBuildStatus] = []
        var arna4p: [ProjectBuildStatus] = []

        for project in projects where !finishedStatuses.contains(project.status) {
            let bom = bomByProject[project.id] ?? []
            let required = bom.filter(isRequired)
            if required.isEmpty { continue }

            let missing = stock.needs(of: required).filter { $0.shortfall > 0 }.map { need in
                MissingPart(
                    bomItemId: need.items[0].id,
                    reference: need.items[0].reference,
                    category:  need.category,
                    value:     need.value,
                    shortfall: need.shortfall
                )
            }
            let status = ProjectBuildStatus(
                projectId:    project.id,
                projectName:  project.name,
                effectType:   project.effectType,
                status:       project.status,
                bomCount:     bom.count,
                missingCount: missing.count,
                missingParts: missing
            )
            switch missing.count {
            case 0:     ready.append(status)
            case 1...3: arna13.append(status)
            default:    arna4p.append(status)
            }
        }
        return BuildTiers(ready: ready, arna13: arna13, arna4Plus: arna4p)
    }

    /// Built or dropped projects are not waiting for parts.
    private static let finishedStatuses: Set<String> = ["complete", "archived"]

    /// Optional rows and the enclosure never hold up a build.
    private static func isRequired(_ item: BOMItem) -> Bool {
        item.isOptional == 0 &&
        item.category.trimmingCharacters(in: .whitespaces).lowercased() != "enclosure"
    }

    // MARK: - Per-row availability

    /// Stock for each row of one project's parts list, keyed by row id.
    /// Rows with no matching inventory part are absent from the result.
    public static func availability(
        of bom: [BOMItem],
        components: [Component]
    ) -> [Int: PartAvailability] {
        let stock = StockIndex(components)
        let rows = bom.map { (item: $0, source: stock.source(for: $0)) }
        let wanted = rows.filter { $0.item.isOptional == 0 }
        let optional = rows.filter { $0.item.isOptional != 0 }
        let needs = stock.needs(of: wanted)
        let needBySource = Dictionary(uniqueKeysWithValues: needs.map { ($0.source, $0) })

        var result: [Int: PartAvailability] = [:]
        for row in rows where stock.isKnown(row.source) {
            if row.item.isOptional == 0, let need = needBySource[row.source] {
                result[row.item.id] = PartAvailability(onHand: need.available, isEnough: need.shortfall == 0)
            } else {
                // Optional rows may only use what the required rows leave over,
                // and they share it. Rows for one exact part go first here too.
                let first = wanted + optional.filter { other in
                    other.source != row.source
                        && stock.partIds(row.source).contains { other.source == .part($0) }
                }
                let before = stock.needs(of: first)
                let after = stock.needs(of: first + optional.filter { $0.source == row.source })
                guard let need = after.first(where: { $0.source == row.source }) else { continue }
                let isEnough = need.shortfall == 0
                    && after.reduce(0) { $0 + $1.shortfall } == before.reduce(0) { $0 + $1.shortfall }
                result[row.item.id] = PartAvailability(onHand: need.available, isEnough: isEnough)
            }
        }
        return result
    }

    // MARK: - Shopping list

    /// What to buy to build one project. Optional rows are left out. The
    /// enclosure is included, because it has to be bought even though it
    /// doesn't block readiness.
    public static func shoppingList(
        for bom: [BOMItem],
        components: [Component],
        listings: [SupplierListing]
    ) -> ShoppingList {
        let stock = StockIndex(components)
        let listingsByPart = Dictionary(grouping: listings, by: \.componentId)
        let needs = stock.needs(of: bom.filter { $0.isOptional == 0 })

        return ShoppingList(lines: needs.filter { $0.shortfall > 0 }.map { need in
            ShoppingLine(
                id:         need.lineId,
                category:   need.category,
                value:      need.value,
                references: need.items.compactMap(\.reference),
                quantity:   need.shortfall,
                listing:    cheapest(stock.partIds(need.source).flatMap { listingsByPart[$0] ?? [] },
                                     quantity: need.shortfall)
            )
        })
    }

    /// The cheapest in-stock listing that sells `quantity` pieces. Prices in
    /// different currencies can't be compared, so US dollars go first. Files
    /// from older versions store a missing price as 0.
    static func cheapest(_ listings: [SupplierListing], quantity: Int = 1) -> SupplierListing? {
        let usable = listings.filter { $0.inStock && $0.price > 0 && ($0.minQuantity ?? 1) <= quantity }
        let currency = usable.contains { $0.currency == "USD" } ? "USD" : usable.map(\.currency).min()
        return usable.filter { $0.currency == currency }.min { $0.price < $1.price }
    }

    // MARK: - Summary

    /// Derives a flat ``DashboardSummary`` from already-computed tiers.
    ///
    /// This is a pure reduction — call it after ``analyze(projects:bomItems:components:)``
    /// rather than recomputing tiers inline.
    ///
    /// - Parameters:
    ///   - components: Full component inventory (used for total quantity and low-stock counts).
    ///   - projects: All projects (used for the total project count).
    ///   - tiers: Pre-computed tier output from ``analyze(projects:bomItems:components:)``.
    /// - Returns: A populated ``DashboardSummary`` ready for display.
    public static func summary(
        components: [Component],
        projects: [Project],
        tiers: BuildTiers
    ) -> DashboardSummary {
        let total    = components.reduce(0) { $0 + countable($1.quantity) }
        let lowStock = components.filter(\.isLowStock).count
        // Builds actively on the bench: prototyping or in production.
        let activeStatuses: Set<String> = ["prototype", "production"]
        let active = projects.filter { activeStatuses.contains($0.status) }.count
        return DashboardSummary(
            totalComponents:  total,
            totalUniqueParts: components.count,
            totalProjects:    projects.count,
            activeBuilds:     active,
            lowStockCount:    lowStock,
            readyToBuild:     tiers.ready.count,
            arna13:           tiers.arna13.count,
            arna4Plus:        tiers.arna4Plus.count
        )
    }

    /// Data files can be edited by hand. Limiting each quantity keeps negative
    /// numbers from cancelling real ones and sums from overflowing.
    fileprivate static func countable(_ quantity: Int) -> Int {
        min(max(quantity, 0), 1_000_000_000)
    }
}

// MARK: - Stock allocation

/// Where a parts-list row takes its parts from.
private enum StockSource: Hashable {
    /// One inventory part: the row is linked to it, or it is the only match.
    case part(Int)
    /// Every inventory part with this category and value (possibly none).
    case matching(PartKey)
}

private typealias StockRow = (item: BOMItem, source: StockSource)

/// The combined demand of all rows that share one source.
private struct Need {
    let source: StockSource
    let items: [BOMItem]
    /// Set when a row is linked, because the linked part is what gets bought.
    let linked: Component?
    let available: Int
    let shortfall: Int

    var category: String { linked?.category ?? items[0].category }
    var value: String { linked?.displayValue ?? items[0].value }
    var lineId: String {
        switch source {
        case .part(let id):      "part \(id)"
        case .matching(let key): "\(key.category)|\(key.value)"
        }
    }
}

/// The inventory, with each part's key worked out once.
private struct StockIndex {
    private var byId:     [Int: Component] = [:]
    private var keyById:  [Int: PartKey]   = [:]
    private var idsByKey: [PartKey: [Int]] = [:]

    init(_ components: [Component]) {
        for c in components where byId[c.id] == nil {
            let key = c.partKey
            byId[c.id] = c
            keyById[c.id] = key
            idsByKey[key, default: []].append(c.id)
        }
    }

    func source(for item: BOMItem) -> StockSource {
        if let id = item.componentId, byId[id] != nil { return .part(id) }
        let key = PartKey(category: item.category, value: item.value)
        if let ids = idsByKey[key], ids.count == 1 { return .part(ids[0]) }
        return .matching(key)
    }

    func partIds(_ source: StockSource) -> [Int] {
        switch source {
        case .part(let id):      [id]
        case .matching(let key): idsByKey[key] ?? []
        }
    }

    func isKnown(_ source: StockSource) -> Bool { !partIds(source).isEmpty }

    func needs(of items: [BOMItem]) -> [Need] {
        needs(of: items.map { ($0, source(for: $0)) })
    }

    /// Rows for one exact part take from that part first. Rows that accept any
    /// matching part share what is left. Sorted, so lists don't shuffle.
    func needs(of rows: [StockRow]) -> [Need] {
        let groups = Dictionary(grouping: rows, by: \.source)
        let demand = groups.mapValues { $0.reduce(0) { $0 + BuildAnalyzer.countable($1.item.quantity) } }

        func left(_ id: Int, after taken: Int) -> Int {
            max(0, BuildAnalyzer.countable(byId[id]?.quantity ?? 0) - taken)
        }
        func order(_ source: StockSource) -> (PartKey?, Int) {
            switch source {
            case .part(let id):      (keyById[id], id)
            case .matching(let key): (key, -1)
            }
        }

        return groups.map { source, rows in
            let available: Int
            var linked: Component?
            switch source {
            case .part(let id):
                available = left(id, after: 0)
                if rows.contains(where: { $0.item.componentId == id }) { linked = byId[id] }
            case .matching:
                available = partIds(source).reduce(0) { $0 + left($1, after: demand[.part($1)] ?? 0) }
            }
            return Need(source: source, items: rows.map(\.item), linked: linked,
                        available: available, shortfall: max(0, (demand[source] ?? 0) - available))
        }
        .sorted {
            let (a, b) = (order($0.source), order($1.source))
            if let x = a.0, let y = b.0, x != y { return x < y }
            return a.1 < b.1
        }
    }
}

// MARK: - Shopping list types

public struct ShoppingLine: Identifiable, Sendable {
    public let id: String
    public let category: String
    public let value: String
    public let references: [String]
    public let quantity: Int
    /// Cheapest saved in-stock listing that sells this quantity, if any.
    public let listing: SupplierListing?

    public var cost: Double? { listing.map { $0.price * Double(quantity) } }
}

public struct ShoppingList: Sendable {
    public let lines: [ShoppingLine]

    public var unpricedCount: Int { lines.filter { $0.listing == nil }.count }

    /// Sum of the priced lines; nil when none are priced or currencies differ.
    public var total: (amount: Double, currency: String)? {
        let currencies = Set(lines.compactMap { $0.listing?.currency })
        guard currencies.count == 1, let currency = currencies.first else { return nil }
        return (lines.compactMap(\.cost).reduce(0, +), currency)
    }

    /// Plain text for pasting into an order or a note.
    public func text(title: String) -> String {
        let body = lines.map { line in
            var row = "\(line.quantity) × \(line.value) \(line.category)"
            if !line.references.isEmpty { row += " (\(line.references.joined(separator: ", ")))" }
            if let sku = line.listing?.sku { row += " — \(sku)" }
            return row
        }
        return (["Shopping list: \(title)"] + body).joined(separator: "\n")
    }
}

// MARK: - PartAvailability

/// How one BOM row stands against inventory.
public struct PartAvailability: Equatable, Sendable {
    /// Pieces this row can draw on. Stock claimed by rows linked to one exact
    /// part is not offered to the unlinked rows of the same value.
    public let onHand: Int
    public let isEnough: Bool
}
