// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import SwiftUI
import WorkshopCore

struct SuppliersView: View {
    @Environment(WorkshopStore.self) private var store

    var body: some View {
        let savedPrices = Dictionary(grouping: store.supplierListings, by: \.supplierId).mapValues(\.count)
        List(store.suppliers) { supplier in
            SupplierRow(supplier: supplier, savedPrices: savedPrices[supplier.id] ?? 0)
        }
        .overlay {
            if store.suppliers.isEmpty {
                ContentUnavailableView("No Suppliers", systemImage: AppSection.suppliers.systemImage)
            }
        }
        .navigationTitle("Suppliers")
    }
}

private struct SupplierRow: View {
    let supplier: Supplier
    let savedPrices: Int

    private var priceCount: String {
        switch savedPrices {
        case 0:  "No saved prices"
        case 1:  "1 saved price"
        default: "\(savedPrices) saved prices"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(supplier.name).fontWeight(.medium)
                    // The only supplier the app can search.
                    if supplier.slug == "mouser" { Badge(text: "Price Lookup", systemImage: "magnifyingglass") }
                }
                Text(priceCount).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if let url = webURL(from: supplier.website) {
                Link("Website", destination: url)
                    .help(url.absoluteString)
                    .accessibilityLabel("\(supplier.name) website")
            }
        }
        .padding(.vertical, 4)
    }
}
