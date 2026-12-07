// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import Foundation

public struct Supplier: Codable, Identifiable, Hashable, Sendable {
    public let id: Int
    public var name: String
    public var slug: String
    public var website: String?
    public var apiType: String
    public var pollEnabled: Int
    public var pollInterval: Int
    public var lastPolledAt: String?
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, name, slug, website
        case apiType      = "api_type"
        case pollEnabled  = "poll_enabled"
        case pollInterval = "poll_interval"
        case lastPolledAt = "last_polled_at"
        case createdAt    = "created_at"
    }
}

// MARK: – Supplier listing (saved price + SKU link)

public struct SupplierListing: Codable, Identifiable, Hashable, Sendable {
    public let id: Int
    public var supplierId: Int
    public var componentId: Int?
    public var sku: String
    public var title: String
    public var price: Double
    public var currency: String
    public var inStock: Bool
    public var url: String?
    public var lastChecked: String
    /// Smallest quantity sold at `price`. Nil in files from older versions means 1.
    public var minQuantity: Int? = nil

    /// The product page, or nil if the saved link is not a web address.
    public var webURL: URL? { WorkshopCore.webURL(from: url) }

    enum CodingKeys: String, CodingKey {
        case id, sku, title, price, currency, url
        case supplierId  = "supplier_id"
        case componentId = "component_id"
        case inStock     = "in_stock"
        case lastChecked = "last_checked"
        case minQuantity = "min_quantity"
    }
}

// MARK: – Schematic

public struct Schematic: Codable, Identifiable, Hashable, Sendable {
    public let id: Int
    public let categoryFolder: String
    public let fileName: String
    public let filePath: String
    public let fileType: String
    public let fileSize: Int?
    public let effectType: String?
    /// Filename-derived search tags. The current index (generate_native_index.py)
    /// writes a JSON array; the legacy web-DB index encoded them as a string.
    public let tags: [String]?
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id, tags
        case categoryFolder = "category_folder"
        case fileName       = "file_name"
        case filePath       = "file_path"
        case fileType       = "file_type"
        case fileSize       = "file_size"
        case effectType     = "effect_type"
        case createdAt      = "created_at"
    }
}

public extension Schematic {
    /// URL of the schematic file **packaged inside the app bundle**, or `nil` if
    /// it isn't bundled.
    ///
    /// The app reads schematic files ONLY from its own bundle — never from the
    /// user's `~/Documents` folder — so it never triggers the macOS
    /// "access files in your Documents folder" permission prompt (which could
    /// otherwise hang the app). Populate the bundle with
    /// `pipeline/tools/package_schematics.py`, which copies the indexed files
    /// into `WorkshopCore/Resources/Schematics/<category>/<file>`.
    var fileURL: URL? {
        guard let base = Bundle.module.resourceURL else { return nil }
        let url = base
            .appendingPathComponent("Schematics", isDirectory: true)
            .appendingPathComponent(categoryFolder, isDirectory: true)
            .appendingPathComponent(fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
