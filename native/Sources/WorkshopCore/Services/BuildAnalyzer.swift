// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import Foundation

// MARK: - BuildAnalyzer

/// Classifies projects into three readiness tiers based on BOM vs on-hand inventory.
///
/// The analyser runs entirely in-memory — no network or server calls are made.
/// All matching is performed against a ``StockKey`` (category + normalised value),
/// so minor formatting differences in supplier data or user input do not cause
/// false "missing" results.
/// A BOM row linked to an inventory part counts that part's stock instead.
///
/// ## Tier Definitions
/// | Tier | Missing-part count | Array |
/// |------|--------------------|-------|
/// | Ready | 0 | ``BuildTiers/ready`` |
/// | ARNA 1–3 | 1–3 | ``BuildTiers/arna13`` |
/// | ARNA 4+ | 4 or more | ``BuildTiers/arna4Plus`` |
///
/// The missing-part count **excludes** optional BOM rows and the enclosure —
/// both are sourced separately and do not gate build readiness.
///
/// > **To change tier thresholds:** Locate the `switch missing.count` block in
/// > ``analyze(projects:bomItems:components:)`` and adjust the `case 1...3:` range.
/// > The ARNA 1–3 / ARNA 4+ boundary is that upper bound (currently `3`).
public struct BuildAnalyzer: Sendable {

    // MARK: - Public entry points

    /// Analyses buildability for every project and returns projects sorted into tiers.
    ///
    /// - Parameters:
    ///   - projects: All projects to evaluate.
    ///   - bomItems: Every BOM row across all projects; rows are filtered by `projectId` internally.
    ///   - components: Current on-hand stock. Each component's `category` + `value` are
    ///     normalised before matching so that, e.g., `"10K Ohm"` and `"10k"` resolve to the
    ///     same ``StockKey``.
    /// - Returns: A ``BuildTiers`` value grouping projects by readiness.
    public static func analyze(
        projects: [Project],
        bomItems: [BOMItem],
        components: [Component]
    ) -> BuildTiers {
        return classifyProjects(
            projects:  projects,
            bomItems:  bomItems,
            components: components,
            listings:  nil
        )
    }

    /// Analyses buildability **and** annotates each missing part with its cheapest known
    /// source from the provided supplier listings.
    ///
    /// Use this overload when you have already fetched ``SupplierSearchResult`` values (e.g.
    /// from ``SupplierSearchService/searchAll(query:mouserKey:)``), so that the returned
    /// ``MissingPart/cheapestSource`` field is populated and an ``ProjectBuildStatus/estimatedCost``
    /// total is calculated for each project.
    ///
    /// - Parameters:
    ///   - projects: All projects to evaluate.
    ///   - bomItems: Every BOM row across all projects.
    ///   - components: Current on-hand stock.
    ///   - listings: Supplier search results keyed by the BOM item `value` string (after
    ///     normalisation). Only in-stock results contribute to the cheapest-source selection.
    ///     Pass an empty dictionary to skip cost annotation.
    /// - Returns: A ``BuildTiers`` value with cost information filled in where available.
    public static func analyze(
        projects: [Project],
        bomItems: [BOMItem],
        components: [Component],
        listings: [String: [SupplierSearchResult]]
    ) -> BuildTiers {
        return classifyProjects(
            projects:  projects,
            bomItems:  bomItems,
            components: components,
            listings:  listings
        )
    }

    // MARK: - Per-row availability

    /// Stock on hand for each row of one project's BOM, keyed by BOM item id,
    /// using the same matching rule as ``analyze(projects:bomItems:components:)``.
    /// Rows with no matching inventory part are absent from the result.
    public static func availability(
        of bom: [BOMItem],
        components: [Component]
    ) -> [Int: PartAvailability] {
        let stock = stockLevels(components)
        let byId  = componentsById(components)
        // Required rows that use the same part share one pile of stock.
        var demand: [StockKey: Int] = [:]
        for item in bom where isRequired(item) {
            demand[stockKey(for: item, byId: byId), default: 0] += item.quantity
        }

        var result: [Int: PartAvailability] = [:]
        for item in bom {
            let key = stockKey(for: item, byId: byId)
            guard let onHand = stock[key] else { continue }
            let needed = isRequired(item) ? demand[key, default: item.quantity] : item.quantity
            result[item.id] = PartAvailability(onHand: onHand, isEnough: onHand >= needed)
        }
        return result
    }

    // MARK: - Shopping list

    /// What to buy to build one project, using the same matching rule as the
    /// build tiers. Optional rows are left out. The enclosure is included,
    /// because it has to be bought even though it doesn't block readiness.
    public static func shoppingList(
        for bom: [BOMItem],
        components: [Component],
        listings: [SupplierListing]
    ) -> ShoppingList {
        let stock = stockLevels(components)
        let byId  = componentsById(components)
        let rows  = Dictionary(grouping: bom.filter { $0.isOptional == 0 }) {
            stockKey(for: $0, byId: byId)
        }

        var lines: [ShoppingLine] = []
        for (key, items) in rows.sorted(by: { ($0.key.category, $0.key.value) < ($1.key.category, $1.key.value) }) {
            let toBuy = items.reduce(0) { $0 + $1.quantity } - stock[key, default: 0]
            guard toBuy > 0, let first = items.first else { continue }

            // A linked row is bought as the part it is linked to.
            let linked = items.lazy.compactMap { $0.componentId.flatMap { byId[$0] } }.first
            let matching = Set(components
                .filter { stockKey(category: $0.category, value: $0.value) == key }
                .map(\.id))
            let cheapest = listings
                .filter { $0.inStock && $0.componentId.map(matching.contains) == true }
                .min { $0.price < $1.price }

            lines.append(ShoppingLine(
                category:   linked?.category ?? first.category,
                value:      linked?.value ?? first.value,
                references: items.compactMap(\.reference),
                quantity:   toBuy,
                listing:    cheapest
            ))
        }
        return ShoppingList(lines: lines)
    }

    // MARK: - Matching rule

    private static func stockKey(category: String, value: String) -> StockKey {
        StockKey(category: normalizeValue(category), value: normalizeValue(value))
    }

    /// The stock a BOM row draws from: the inventory part it is linked to, if
    /// any, otherwise whatever matches its own category and value.
    private static func stockKey(for item: BOMItem, byId: [Int: Component]) -> StockKey {
        if let id = item.componentId, let linked = byId[id] {
            return stockKey(category: linked.category, value: linked.value)
        }
        return stockKey(category: item.category, value: item.value)
    }

    private static func stockLevels(_ components: [Component]) -> [StockKey: Int] {
        var stock: [StockKey: Int] = [:]
        for c in components {
            stock[stockKey(category: c.category, value: c.value), default: 0] += c.quantity
        }
        return stock
    }

    private static func componentsById(_ components: [Component]) -> [Int: Component] {
        Dictionary(components.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Optional rows and the enclosure never hold up a build.
    private static func isRequired(_ item: BOMItem) -> Bool {
        item.isOptional == 0 &&
        item.category.trimmingCharacters(in: .whitespaces).lowercased() != "enclosure"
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
    ///   - tiers: Pre-computed tier output from one of the `analyze` overloads.
    /// - Returns: A populated ``DashboardSummary`` ready for display.
    public static func summary(
        components: [Component],
        projects: [Project],
        tiers: BuildTiers
    ) -> DashboardSummary {
        let total    = components.reduce(0) { $0 + $1.quantity }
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

    // MARK: - Value normalisation

    /// Canonicalises a component value string so that superficially different representations
    /// of the same part produce an identical ``StockKey``.
    ///
    /// Transformations applied (in order):
    /// 1. Strip leading/trailing whitespace (handles copy-paste artefacts from datasheets).
    /// 2. Lowercase the entire string.
    /// 3. Remove the word `"ohm"` / `"ohms"` with optional surrounding space, so that
    ///    `"10k ohm"`, `"10K Ohm"`, and `"10k"` all become `"10k"`.
    /// 4. Remove a bare `"r"` suffix that some resistor shorthands append (e.g. `"470r"` →
    ///    `"470r"` is already fine; this step is a no-op for canonical forms but strips
    ///    artefacts like `"4.7kr"` → `"4.7k"`).
    ///
    /// The function is intentionally conservative — it does not attempt to convert between
    /// `"10000"`, `"10k"`, and `"10 kΩ"` because those conversions require unit parsing.
    /// Add a dedicated numeric normaliser if your data set contains mixed numeric/shorthand values.
    ///
    /// - Parameter raw: The raw string from a BOM row or component record.
    /// - Returns: A normalised string suitable for use in a ``StockKey``.
    static func normalizeValue(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces).lowercased()

        // Unicode ohm signs → the word, so the ohm-stripper below catches them.
        // e.g. "470Ω" → "470", "10kΩ" → "10k"
        s = s.replacingOccurrences(of: "\u{2126}", with: "ohm") // Ω OHM SIGN
        s = s.replacingOccurrences(of: "\u{03C9}", with: "ohm") // ω greek omega
        s = s.replacingOccurrences(of: "\u{03A9}", with: "ohm") // Ω greek capital omega

        // Remove " ohms" / " ohm" (with optional preceding space).
        // e.g. "10k ohm" → "10k", "470 ohms" → "470"
        s = s.replacingOccurrences(
            of: #"\s*ohms?\b"#,
            with: "",
            options: .regularExpression
        )

        // European embedded-multiplier shorthand: the multiplier letter stands in
        // for the decimal point. "4k7" → "4.7k", "2n2" → "2.2n", "1m5" → "1.5m".
        s = s.replacingOccurrences(
            of: #"^(\d+)([kmunpf])(\d+)$"#,
            with: "$1.$3$2",
            options: .regularExpression
        )

        // Strip a stray trailing "r" after a multiplier suffix ("4.7kr" → "4.7k").
        s = s.replacingOccurrences(
            of: #"([kmunpfhva])r$"#,
            with: "$1",
            options: .regularExpression
        )

        // A bare trailing "r" on a plain number is resistor shorthand for ohms:
        // "470r" ≡ "470 ohm" ≡ "470". Strip it so all three forms match.
        s = s.replacingOccurrences(
            of: #"^(\d+(?:\.\d+)?)r$"#,
            with: "$1",
            options: .regularExpression
        )

        return s
    }

    // MARK: - Private helpers

    /// Shared classification logic used by both public `analyze` overloads.
    ///
    /// - Parameters:
    ///   - projects: Projects to classify.
    ///   - bomItems: All BOM rows (will be filtered per project).
    ///   - components: Current on-hand stock.
    ///   - listings: Optional supplier listings dictionary; `nil` disables cost annotation.
    private static func classifyProjects(
        projects: [Project],
        bomItems: [BOMItem],
        components: [Component],
        listings: [String: [SupplierSearchResult]]?
    ) -> BuildTiers {
        let stock = stockLevels(components)
        let byId  = componentsById(components)
        var ready:  [ProjectBuildStatus] = []
        var arna13: [ProjectBuildStatus] = []
        var arna4p: [ProjectBuildStatus] = []

        for project in projects {
            let bom = bomItems.filter { $0.projectId == project.id }
            // Projects with no BOM rows are skipped — they cannot be classified.
            if bom.isEmpty { continue }

            var missing: [MissingPart] = []

            // Optional rows and the enclosure don't count (see isRequired).
            // Aggregate the remaining demand per StockKey first so duplicate
            // BOM lines can't each claim the full on-hand quantity.
            let required = bom.filter(isRequired)
            var demand: [StockKey: Int] = [:]
            var representative: [StockKey: BOMItem] = [:]
            for item in required {
                let key = stockKey(for: item, byId: byId)
                demand[key, default: 0] += item.quantity
                if representative[key] == nil { representative[key] = item }
            }

            // Stable iteration order so missing-part chips don't shuffle between runs.
            for (key, needed) in demand.sorted(by: { ($0.key.category, $0.key.value) < ($1.key.category, $1.key.value) }) {
                guard let item = representative[key] else { continue }
                let onHand   = stock[key] ?? 0
                let shortfall = max(0, needed - onHand)
                guard shortfall > 0 else { continue }

                // Attempt to find the cheapest in-stock listing for this part.
                let cheapest: CheapestSource? = listings.flatMap { dict in
                    let normVal = normalizeValue(item.value)
                    let candidates = (dict[normVal] ?? []).filter(\.inStock)
                    guard let best = candidates.min(by: { $0.price < $1.price }) else {
                        return nil
                    }
                    return CheapestSource(
                        supplier: best.supplierName,
                        price:    best.price,
                        inStock:  true
                    )
                }

                missing.append(MissingPart(
                    bomItemId:     item.id,
                    reference:     item.reference,
                    category:      item.category,
                    value:         item.value,
                    shortfall:     shortfall,
                    cheapestSource: cheapest
                ))
            }

            // Sum unit prices × shortfall quantities to produce a rough restock cost.
            let estimatedCost: Double? = {
                guard listings != nil else { return nil }
                let total = missing.reduce(0.0) { acc, part in
                    let unitPrice = part.cheapestSource?.price ?? 0
                    return acc + unitPrice * Double(part.shortfall)
                }
                return total > 0 ? total : nil
            }()

            let status = ProjectBuildStatus(
                projectId:     project.id,
                projectName:   project.name,
                effectType:    project.effectType,
                status:        project.status,
                bomCount:      bom.count,
                missingCount:  missing.count,
                missingParts:  missing,
                estimatedCost: estimatedCost
            )

            // ── Tier assignment ────────────────────────────────────────────────────────
            // TO CHANGE TIER THRESHOLDS:
            //   • The ARNA 1–3 / ARNA 4+ boundary is the upper bound of `case 1...3:`.
            //     Change `3` to a higher number to make the "nearly ready" bucket wider.
            //   • The Ready / ARNA boundary is fixed at 0 missing parts (case 0).
            switch missing.count {
            case 0:
                // ── Ready ─────────────────────────────────────────────────────────────
                // Every BOM line is fully covered by on-hand stock.
                // This project can be started immediately without ordering parts.
                ready.append(status)

            case 1...3:
                // ── ARNA 1–3 (Almost Ready, Needs A Few) ──────────────────────────────
                // A small number of parts are missing. These projects are strong candidates
                // for the next supplier order; a single small purchase unlocks the build.
                // ARNA 1–3 boundary: upper bound is 3. Adjust here if needed.
                arna13.append(status)

            default:
                // ── ARNA 4+ ───────────────────────────────────────────────────────────
                // Four or more parts are missing. The build requires a more substantial
                // restock before it can proceed. Lower-priority for near-term scheduling.
                arna4p.append(status)
            }
        }

        return BuildTiers(ready: ready, arna13: arna13, arna4Plus: arna4p)
    }
}

// MARK: - Shopping list types

public struct ShoppingLine: Identifiable, Sendable {
    public let category: String
    public let value: String
    public let references: [String]
    public let quantity: Int
    /// Cheapest saved in-stock listing for this part, if any.
    public let listing: SupplierListing?

    public var id: String { "\(category)|\(value)" }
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
    public let onHand: Int
    public let isEnough: Bool
}

// MARK: - StockKey

/// A normalised composite key used to match BOM lines against on-hand inventory.
///
/// Both fields are lowercased and run through ``BuildAnalyzer/normalizeValue(_:)``
/// before the key is constructed, so that minor formatting differences in supplier
/// data or user entry do not produce false mismatches.
///
/// Example equivalent keys:
/// ```
/// StockKey(category: "resistor", value: "10k ohm")
/// StockKey(category: "Resistor", value: "10K")   // same after normalisation
/// ```
private struct StockKey: Hashable {
    /// Normalised component category (e.g. `"resistor"`, `"capacitor"`).
    let category: String
    /// Normalised component value (e.g. `"10k"`, `"100n"`, `"1n4148"`).
    let value: String
}
