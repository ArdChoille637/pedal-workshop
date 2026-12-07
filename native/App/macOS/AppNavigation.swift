// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import SwiftUI
import WorkshopCore

/// The sidebar sections, in the order of their Cmd-1…7 shortcuts.
enum AppSection: CaseIterable, Identifiable {
    case dashboard, inventory, projects, clients, schematics, suppliers, priceLookup

    var id: Self { self }

    var title: String {
        switch self {
        case .dashboard:   "Dashboard"
        case .inventory:   "Inventory"
        case .projects:    "Projects"
        case .clients:     "Clients"
        case .schematics:  "Schematics"
        case .suppliers:   "Suppliers"
        case .priceLookup: "Price Lookup"
        }
    }

    var systemImage: String {
        switch self {
        case .dashboard:   "square.grid.2x2"
        case .inventory:   "shippingbox"
        case .projects:    "folder"
        case .clients:     "person.2"
        case .schematics:  "doc.text.image"
        case .suppliers:   "truck.box"
        case .priceLookup: "magnifyingglass"
        }
    }
}

/// Where the main window is: its section, the pages pushed on top, and which
/// "add" sheet is open. Shared so menu commands, the sidebar and dashboard
/// cards all work the same way.
@Observable
@MainActor
final class AppNavigation {
    /// Things with an "add" sheet. The view that owns the sheet presents it
    /// with `.sheet(isPresented: navigation.isAdding(.project))`.
    enum NewItem {
        case component, scan, project, projectPart, client

        var title: String {
            switch self {
            case .component:   "New Part"
            case .scan:        "Scan Barcodes"
            case .project:     "New Project"
            case .projectPart: "Add Part to Project"
            case .client:      "New Client"
            }
        }
    }

    private(set) var section = AppSection.dashboard
    /// Pushed pages. Links must use `NavigationLink(value:)`, or the page is
    /// not in here and `open` can't close it.
    var path = NavigationPath()
    var adding: NewItem?
    /// Inventory's low-stock filter.
    var lowStockOnly = false

    /// Shows a section's first page, also when it is already the current section.
    func open(_ section: AppSection, lowStockOnly: Bool = false) {
        adding = nil
        path = NavigationPath()
        self.section = section
        self.lowStockOnly = lowStockOnly
    }

    /// What Cmd-N adds on the current page.
    var newItem: NewItem? {
        switch section {
        case .inventory: .component
        case .clients:   .client
        case .projects:  path.isEmpty ? .project : .projectPart
        case .dashboard: path.isEmpty ? nil : .projectPart
        case .schematics, .suppliers, .priceLookup: nil
        }
    }

    func isAdding(_ item: NewItem) -> Binding<Bool> {
        Binding(
            get: { self.adding == item },
            set: { shown in
                if shown { self.adding = item } else if self.adding == item { self.adding = nil }
            })
    }
}
