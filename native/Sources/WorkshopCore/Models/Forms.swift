// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import Foundation

// MARK: – Form binding structs (not Codable, not persisted)

public struct ComponentForm: Sendable {
    public var category: String = "resistor"
    public var subcategory: String = ""
    public var value: String = ""
    public var valueUnit: String = ""
    public var package: String = ""
    public var description: String = ""
    public var manufacturer: String = ""
    public var mpn: String = ""
    public var quantity: Int = 0
    public var minQuantity: Int = 5
    public var location: String = ""
    public var notes: String = ""
    /// Stock when editing began; nil for a new part.
    private var originalQuantity: Int?

    public init() {}

    /// A new part from a scanned label, with `quantity` pieces in stock.
    public init(barcode: ParsedBarcode, quantity: Int) {
        self.mpn      = barcode.mpn ?? barcode.supplierPN ?? ""
        self.value    = mpn
        self.quantity = min(max(quantity, 0), Component.maxQuantity)
        if let number = barcode.supplierPN { self.notes = "Supplier PN: \(number)" }
    }

    public init(from component: Component) {
        self.category     = component.category
        self.subcategory  = component.subcategory ?? ""
        self.value        = component.value
        self.valueUnit    = component.valueUnit ?? ""
        self.package      = component.package ?? ""
        self.description  = component.description ?? ""
        self.manufacturer = component.manufacturer ?? ""
        self.mpn          = component.mpn ?? ""
        self.quantity     = component.quantity
        self.minQuantity  = component.minQuantity
        self.location     = component.location ?? ""
        self.notes        = component.notes ?? ""
        self.originalQuantity = component.quantity
    }

    /// `component` with this form's fields. Pass the store's current record:
    /// the quantity is applied as a difference, so stock added while the form
    /// was open is not lost.
    public func applied(to component: Component) -> Component {
        var updated = component
        let isSamePart = category == component.category && value == component.value
            && valueUnit == (component.valueUnit ?? "")
        if !isSamePart { updated.valueNumeric = nil }
        // The form has no subcategory field, so a new category makes it wrong.
        updated.subcategory  = category == component.category ? subcategory.nilIfEmpty : nil
        updated.category     = category
        updated.value        = value
        updated.valueUnit    = valueUnit.nilIfEmpty
        updated.package      = package.nilIfEmpty
        updated.description  = description.nilIfEmpty
        updated.manufacturer = manufacturer.nilIfEmpty
        updated.mpn          = mpn.nilIfEmpty
        updated.minQuantity  = minQuantity
        updated.location     = location.nilIfEmpty
        updated.notes        = notes.nilIfEmpty
        let (change, changeOverflows) = quantity.subtractingReportingOverflow(originalQuantity ?? component.quantity)
        let (total, totalOverflows) = component.quantity.addingReportingOverflow(change)
        updated.quantity = changeOverflows || totalOverflows ? quantity : max(0, total)
        return updated
    }
}

public struct ProjectForm: Sendable {
    public var name: String = ""
    public var effectType: String = ""
    public var status: String = "design"
    public var description: String = ""
    public var notes: String = ""

    public init() {}

    public init(name: String, effectType: String = "", status: String = "design",
                description: String = "", notes: String = "") {
        self.name = name; self.effectType = effectType; self.status = status
        self.description = description; self.notes = notes
    }

    public init(from project: Project) {
        self.name        = project.name
        self.effectType  = project.effectType ?? ""
        self.status      = project.status
        self.description = project.description ?? ""
        self.notes       = project.notes ?? ""
    }
}

public struct BOMItemForm: Sendable {
    public var reference: String = ""
    public var category: String = "resistor"
    public var value: String = ""
    public var quantity: Int = 1
    public var notes: String = ""
    public var isOptional: Bool = false
    public var componentId: Int? = nil
    /// The part this row named when its link was saved or picked.
    private var linkedPart: PartKey?

    public init() {}

    public init(from item: BOMItem) {
        self.reference   = item.reference ?? ""
        self.category    = item.category
        self.value       = item.value
        self.quantity    = item.quantity
        self.notes       = item.notes ?? ""
        self.isOptional  = item.isOptional != 0
        self.componentId = item.componentId
        if item.componentId != nil { linkedPart = partKey }
    }

    private var partKey: PartKey { PartKey(category: category, value: value) }

    /// Links the row to an inventory part. The row keeps its own value, so a
    /// substitute can be linked; an empty value is filled in.
    public mutating func link(to component: Component) {
        componentId = component.id
        category = component.category
        if value.trimmingCharacters(in: .whitespaces).isEmpty { value = component.displayValue }
        linkedPart = partKey
    }

    /// True when saving will remove the inventory link, because the value or
    /// category changed after the link was made. Keeping it would count the
    /// wrong stock.
    public var dropsLink: Bool {
        guard componentId != nil, let linkedPart else { return false }
        return linkedPart != partKey
    }

    /// The link to save.
    var savedComponentId: Int? { dropsLink ? nil : componentId }

    /// `item` with this form's fields; its id, project and creation date are kept.
    public func applied(to item: BOMItem) -> BOMItem {
        var updated = item
        updated.reference   = reference.nilIfEmpty
        updated.category    = category
        updated.value       = value
        updated.quantity    = quantity
        updated.notes       = notes.nilIfEmpty
        updated.isOptional  = isOptional ? 1 : 0
        updated.componentId = savedComponentId
        return updated
    }
}

// MARK: – Utility

extension String {
    public var nilIfEmpty: String? { isEmpty ? nil : self }
}
