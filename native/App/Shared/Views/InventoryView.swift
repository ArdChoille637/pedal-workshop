// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import SwiftUI
import WorkshopCore

struct InventoryView: View {
    @Environment(WorkshopStore.self) private var store
    @Environment(AppNavigation.self) private var navigation

    @State private var selection: Component.ID?
    @State private var order = [KeyPathComparator(\Component.category), KeyPathComparator(\Component.value)]
    @State private var editing: Component?
    @State private var pricing: Component?
    @State private var deleting: Component?
    /// Parts that were low since the low-stock filter was last applied. They
    /// stay listed when restocked: if the row left, the next click on its
    /// stepper would change the part that moved into its place.
    @State private var lowStockIds: Set<Component.ID> = []

    var body: some View {
        @Bindable var store = store
        @Bindable var navigation = navigation
        let shown = shown
        // Only a visible row counts, so Delete can't hit a part the search hides.
        let selected = shown.first { $0.id == selection }

        Group {
            if store.components.isEmpty {
                emptyInventory
            } else if shown.isEmpty {
                noMatches
            } else {
                table(shown, selected: selected)
            }
        }
        .onChange(of: lowStock) { lowStockIds.formUnion($1) }
        .onChange(of: navigation.lowStockOnly, initial: true) { applyLowStockFilter() }
        .onChange(of: store.componentSearch) { applyLowStockFilter() }
        .onChange(of: store.componentCategory) { applyLowStockFilter() }
        .onChange(of: store.isLoading) { applyLowStockFilter() }
        .navigationTitle("Inventory")
        .navigationSubtitle("\(shown.count) part\(shown.count == 1 ? "" : "s")")
        .searchable(text: $store.componentSearch, prompt: "Value, description or part number")
        .toolbar {
            ToolbarItemGroup {
                Picker("Category", selection: $store.componentCategory) {
                    Text("All Categories").tag("")
                    ForEach(store.componentCategories, id: \.self) { Text(displayName($0)).tag($0) }
                }
                Toggle("Low Stock", systemImage: "exclamationmark.triangle", isOn: $navigation.lowStockOnly)
                    .help("Show only parts below their minimum quantity")
            }
            ToolbarItemGroup {
                Button("Edit", systemImage: "pencil") { editing = selected }
                    .help("Edit the selected part (Return)")
                    .disabled(selected == nil)
                Button("Find Prices", systemImage: "tag") { pricing = selected }
                    .help("Find prices for the selected part")
                    .disabled(selected == nil)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Scan Barcodes", systemImage: "barcode.viewfinder") { navigation.adding = .scan }
                    .help("Add stock with a barcode scanner (⌘K)")
                Button("New Part", systemImage: "plus") { navigation.adding = .component }
                    .help("Add a part (⌘N)")
            }
        }
        .sheet(isPresented: navigation.isAdding(.component)) {
            ComponentFormView { new in
                // A part hidden by the filter looks unsaved and gets added twice.
                if !new.isLowStock { navigation.lowStockOnly = false }
                selection = new.id
            }
        }
        .sheet(isPresented: navigation.isAdding(.scan)) { BarcodeEntryView() }
        .sheet(item: $editing) { ComponentFormView(editing: $0) }
        .sheet(item: $pricing) { PriceLookupView(component: $0) }
        .confirmationDialog(
            "Delete “\(deleting?.displayValue ?? "")”?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { component in
            Button("Delete", role: .destructive) {
                Task { await store.perform { try await store.deleteComponent(component) } }
            }
        } message: { _ in
            Text("The part and its saved prices are removed. Projects that use it keep their parts lists.")
        }
    }

    private var lowStock: Set<Component.ID> { Set(store.lowStockComponents.map(\.id)) }

    private func applyLowStockFilter() { lowStockIds = lowStock }

    private var shown: [Component] {
        store.filteredComponents
            .filter { !navigation.lowStockOnly || $0.isLowStock || lowStockIds.contains($0.id) }
            .sorted(using: order)
    }

    private func table(_ components: [Component], selected: Component?) -> some View {
        Table(components, selection: $selection, sortOrder: $order) {
            TableColumn("Value", value: \.value) { Text($0.displayValue).fontWeight(.medium) }
                .width(min: 90, ideal: 130)
            TableColumn("Category", value: \.category) { Text(displayName($0.category)) }
                .width(min: 80, ideal: 100)
            TableColumn("Description", value: \.details) { component in
                Text(component.details).foregroundStyle(.secondary).help(component.details)
            }
            .width(min: 100, ideal: 220)
            TableColumn("Location", value: \.locationText) { Text($0.locationText).foregroundStyle(.secondary) }
                .width(min: 60, ideal: 90)
            // Not sortable: the row would move away while its stepper is clicked.
            TableColumn("In Stock") { StockCell(store: store, component: $0) }
                .width(min: 96, ideal: 100)
            TableColumn("Best Price") { component in
                if let listing = store.cheapestListing(for: component) {
                    Text(Money.format(listing.price, currency: listing.currency)).monospacedDigit()
                }
            }
            .width(min: 64, ideal: 80)
        }
        .contextMenu(forSelectionType: Component.ID.self) { ids in
            if let component = components.first(where: { ids.contains($0.id) }) {
                Button("Edit…") { editing = component }
                Button("Find Prices…") { pricing = component }
                Divider()
                Button("Delete…", role: .destructive) { deleting = component }
            }
        } primaryAction: { ids in
            editing = components.first { ids.contains($0.id) }
        }
        .onKeyPress(.return) {
            guard let selected else { return .ignored }
            editing = selected
            return .handled
        }
        .onDeleteCommand { deleting = selected }
    }

    @ViewBuilder
    private var emptyInventory: some View {
        if store.summary == nil {
            ContentUnavailableView("Inventory Not Available", systemImage: "exclamationmark.triangle",
                description: Text("Some data files could not be loaded. Choose View > Refresh to try again."))
        } else {
            ContentUnavailableView {
                Label("No Parts", systemImage: AppSection.inventory.systemImage)
            } description: {
                Text("Add the parts you have, or scan their bag labels.")
            } actions: {
                Button("New Part…") { navigation.adding = .component }
                Button("Scan Barcodes…") { navigation.adding = .scan }
            }
        }
    }

    private var noMatches: some View {
        ContentUnavailableView {
            Label("No Matching Parts", systemImage: "magnifyingglass")
        } description: {
            Text(navigation.lowStockOnly
                 ? "No part that matches is below its minimum quantity."
                 : "No part matches the search and category.")
        } actions: {
            Button("Show All Parts") {
                store.componentSearch = ""
                store.componentCategory = ""
                navigation.lowStockOnly = false
            }
        }
    }
}

private extension Component {
    var details: String { [description, package].compactMap { $0 }.joined(separator: ", ") }
    var locationText: String { location ?? "" }
}

/// Stock with + and −. Low stock has a symbol as well as a colour.
private struct StockCell: View {
    /// Passed in: table cells can be laid out without the environment, which crashes.
    let store: WorkshopStore
    let component: Component

    var body: some View {
        HStack(spacing: 4) {
            Stepper("Stock of \(component.displayValue)") { adjust(1) } onDecrement: { adjust(-1) }
                .labelsHidden()
                .accessibilityValue("\(component.quantity)\(component.isLowStock ? ", low stock" : "")")
            Text(component.quantity, format: .number).monospacedDigit()
            if component.isLowStock {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help("Below your minimum of \(component.minQuantity)")
                    .accessibilityHidden(true)
            }
        }
    }

    private func adjust(_ delta: Int) {
        Task { await store.perform { try await store.adjustQuantity(component: component, delta: delta) } }
    }
}
