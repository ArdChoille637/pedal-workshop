// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import SwiftUI
import WorkshopCore

/// The sidebar's "Price Lookup": a free search that saves nothing.
/// `PriceLookupView` is the one that saves prices for an inventory part.
struct PartSearchView: View {
    @State private var search = PartSearch()

    var body: some View {
        VStack(spacing: 0) {
            PartSearchBar(search: search)
            Divider()
            PartSearchResults(search: search) { PriceResultRow(result: $0) }
        }
        .navigationTitle("Price Lookup")
        .onDisappear { search.cancel() }
    }
}

// MARK: – Shared by both price searches

/// One supplier search at a time. Starting a new one drops the old one, so
/// results always belong to the last query.
@Observable
@MainActor
final class PartSearch {
    var query: String
    private(set) var results: [SupplierSearchResult] = []
    private(set) var failures: [String] = []
    private(set) var isLoading = false
    /// The last finished query.
    private(set) var searchedQuery: String?
    private var task: Task<Void, Never>?

    init(query: String = "") { self.query = query }

    var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }

    func start(in store: WorkshopStore) {
        let query = trimmedQuery
        guard !query.isEmpty, store.hasMouserKey else { return }
        cancel()
        results = []
        failures = []
        searchedQuery = nil
        isLoading = true
        task = Task {
            let outcome = await store.searchSuppliers(query: query)
            guard !Task.isCancelled else { return }
            results = outcome.results
            failures = outcome.failures
            searchedQuery = query
            isLoading = false
        }
    }

    func cancel() {
        task?.cancel()
        isLoading = false
    }
}

struct PartSearchBar: View {
    @Environment(WorkshopStore.self) private var store
    @Bindable var search: PartSearch

    var body: some View {
        HStack {
            TextField("Search parts", text: $search.query, prompt: Text("1N4148, 100k resistor, TL072"))
                .textFieldStyle(.roundedBorder)
                .onSubmit { search.start(in: store) }
            Button("Search") { search.start(in: store) }
                .disabled(search.trimmedQuery.isEmpty || !store.hasMouserKey)
        }
        .padding(12)
    }
}

/// The result list, or why there is none.
struct PartSearchResults<Row: View>: View {
    @Environment(WorkshopStore.self) private var store
    let search: PartSearch
    @ViewBuilder let row: (SupplierSearchResult) -> Row

    var body: some View {
        Group {
            if search.isLoading {
                ProgressView("Searching…")
            } else if !search.results.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    if !search.failures.isEmpty {
                        InlineError(message: search.failures.joined(separator: "\n")).padding(12)
                    }
                    List(search.results) { row($0) }
                }
            } else if !store.hasMouserKey {
                ContentUnavailableView {
                    Label("Mouser Key Needed", systemImage: "key")
                } description: {
                    Text("Prices come from Mouser. Get a free API key at mouser.com/api-hub and add it in Settings.")
                } actions: {
                    SettingsLink { Text("Open Settings…") }
                }
            } else if !search.failures.isEmpty {
                ContentUnavailableView("Search Failed", systemImage: "exclamationmark.triangle",
                    description: Text(search.failures.joined(separator: "\n")))
            } else if let query = search.searchedQuery {
                ContentUnavailableView("No Results", systemImage: "magnifyingglass",
                    description: Text("Mouser has no match for “\(query)”. Try a different search."))
            } else {
                ContentUnavailableView("Search for Parts", systemImage: "magnifyingglass",
                    description: Text("See current prices and stock at Mouser."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
