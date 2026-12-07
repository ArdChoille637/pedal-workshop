// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import SwiftUI
import WorkshopCore

/// Finds prices for one inventory part and saves them.
struct PriceLookupView: View {
    @Environment(WorkshopStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    private let component: Component

    @State private var search: PartSearch
    @State private var deleting: SupplierListing?
    @State private var errorMessage: String?

    init(component: Component) {
        self.component = component
        _search = State(initialValue: PartSearch(query: component.priceSearchQuery))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                PartSearchBar(search: search)
                if let errorMessage {
                    InlineError(message: errorMessage)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding([.horizontal, .bottom], 12)
                }
                Divider()
                HStack(spacing: 0) {
                    resultsPanel
                    Divider()
                    savedPanel.frame(width: 260)
                }
            }
            .navigationTitle("Prices for \(component.displayValue)")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .frame(width: 780, height: 540)
        .onAppear { search.start(in: store) }
        .onDisappear { search.cancel() }
        .confirmationDialog(
            "Remove the saved price for “\(deleting?.sku ?? "")”?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { listing in
            Button("Remove", role: .destructive) {
                perform { try await store.deleteSupplierListing(listing) }
            }
        }
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
            .padding(12)
    }

    private var resultsPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            header("Search Results")
            PartSearchResults(search: search) { result in
                PriceResultRow(result: result, saved: savedListing(for: result)) {
                    perform { try await store.saveSupplierListing(result, for: component) }
                }
            }
        }
    }

    private var savedPanel: some View {
        let listings = store.listingsFor(component)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                header("Saved Prices")
                Spacer()
                if let best = store.cheapestListing(for: component) {
                    Text("Best \(Money.format(best.price, currency: best.currency))")
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        .help("Cheapest price in stock for a single piece")
                        .padding(.trailing, 12)
                }
            }
            if listings.isEmpty {
                ContentUnavailableView("No Saved Prices", systemImage: "tag",
                    description: Text("Save a search result to use its price in shopping lists."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(listings) { listing in
                    SavedListingRow(
                        listing: listing,
                        supplierName: store.suppliers.first { $0.id == listing.supplierId }?.name ?? "Unknown supplier"
                    ) { deleting = listing }
                }
            }
        }
    }

    private func savedListing(for result: SupplierSearchResult) -> SupplierListing? {
        guard let supplier = store.suppliers.first(where: { $0.slug == result.supplierSlug }) else { return nil }
        return store.listingsFor(component).first { $0.supplierId == supplier.id && $0.sku == result.sku }
    }

    /// The main window's alert can't appear over this sheet.
    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        errorMessage = nil
        Task {
            do { try await work() } catch { errorMessage = error.localizedDescription }
        }
    }
}

// MARK: – Rows

struct PriceResultRow: View {
    let result: SupplierSearchResult
    /// The price already saved for this result, if any.
    var saved: SupplierListing?
    /// Nil hides the save button.
    var onSave: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(result.title).lineLimit(2)
                HStack(spacing: 6) {
                    Badge(text: result.supplierName)
                    Text(result.sku).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(result.priceString).fontWeight(.semibold).monospacedDigit()
                if result.minQuantity > 1 {
                    Text("Minimum \(result.minQuantity)").font(.callout).foregroundStyle(.secondary)
                }
                StockLabel(text: result.inStock ? "In stock" : "Out of stock",
                           level: result.inStock ? .enough : .none)
            }
            HStack(spacing: 8) {
                if let url = result.url { BrowserLink(url: url) }
                if let onSave, result.price != nil { saveButton(onSave) }
            }
        }
        .padding(.vertical, 4)
    }

    private func saveButton(_ action: @escaping () -> Void) -> some View {
        let (title, symbol) = if saved == nil {
            ("Save Price", "plus.circle")
        } else if isCurrent {
            ("Price Saved", "checkmark.circle.fill")
        } else {
            ("Update Saved Price", "arrow.clockwise.circle")
        }
        return Button(title, systemImage: symbol, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help(title)
            .disabled(isCurrent)
    }

    private var isCurrent: Bool {
        guard let saved else { return false }
        return saved.price == result.price && saved.currency == result.currency
            && saved.inStock == result.inStock && (saved.minQuantity ?? 1) == result.minQuantity
    }
}

private struct SavedListingRow: View {
    let listing: SupplierListing
    let supplierName: String
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(listing.sku).lineLimit(1).help(listing.title)
                Text(supplierName).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                // Older versions stored a missing price as 0.
                Text(listing.price > 0 ? Money.format(listing.price, currency: listing.currency) : "No price")
                    .fontWeight(.semibold).monospacedDigit()
                if let minimum = listing.minQuantity, minimum > 1 {
                    Text("Minimum \(minimum)").font(.callout).foregroundStyle(.secondary)
                }
            }
            Image(systemName: listing.inStock ? "checkmark.circle.fill" : "xmark.circle")
                .foregroundStyle(listing.inStock ? .green : .secondary)
                .help(listing.inStock ? "In stock when saved" : "Out of stock when saved")
                .accessibilityLabel(listing.inStock ? "In stock when saved" : "Out of stock when saved")
            if let url = listing.webURL { BrowserLink(url: url) }
            Button("Remove Saved Price", systemImage: "trash", role: .destructive, action: onDelete)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Remove this saved price")
        }
        .padding(.vertical, 2)
    }
}

private struct BrowserLink: View {
    let url: URL

    var body: some View {
        Link(destination: url) { Label("Open in Browser", systemImage: "safari") }
            .labelStyle(.iconOnly)
            .help("Open in browser")
    }
}
