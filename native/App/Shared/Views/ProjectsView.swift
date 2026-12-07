// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import AppKit
import SwiftUI
import WorkshopCore

struct ProjectsView: View {
    @Environment(WorkshopStore.self) private var store
    @Environment(AppNavigation.self) private var navigation

    @State private var editing: Project?
    @State private var deleting: Project?

    var body: some View {
        Group {
            if store.projects.isEmpty {
                empty
            } else {
                List(store.projects) { project in
                    NavigationLink(value: project) { ProjectRow(project: project) }
                        .contextMenu {
                            Button("Edit…") { editing = project }
                            Divider()
                            Button("Delete…", role: .destructive) { deleting = project }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("Delete", systemImage: "trash", role: .destructive) { deleting = project }
                        }
                }
            }
        }
        .navigationTitle("Projects")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New Project", systemImage: "plus") { navigation.adding = .project }
                    .help("Add a project (⌘N)")
            }
        }
        .sheet(isPresented: navigation.isAdding(.project)) { ProjectFormView() }
        .sheet(item: $editing) { ProjectFormView(editing: $0) }
        .confirmationDialog(
            "Delete “\(deleting?.name ?? "")”?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { project in
            Button("Delete", role: .destructive) {
                Task { await store.perform { try await store.deleteProject(project) } }
            }
        } message: { _ in
            Text("The project and its parts list are deleted. Client jobs are kept. This can't be undone.")
        }
    }

    @ViewBuilder
    private var empty: some View {
        if store.summary == nil {
            ContentUnavailableView("Projects Not Available", systemImage: "exclamationmark.triangle",
                description: Text("Some data files could not be loaded. Choose View > Refresh to try again."))
        } else {
            ContentUnavailableView {
                Label("No Projects", systemImage: AppSection.projects.systemImage)
            } description: {
                Text("Add a pedal project to list its parts and see what you still need.")
            } actions: {
                Button("New Project…") { navigation.adding = .project }
            }
        }
    }
}

private struct ProjectRow: View {
    let project: Project

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(project.name).font(.headline)
                if let type = project.effectType {
                    Text(displayName(type)).font(.callout).foregroundStyle(.secondary)
                }
                if let description = project.description {
                    Text(description).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            Badge(text: displayName(project.status))
        }
        .padding(.vertical, 4)
    }
}

// MARK: – Project page

struct ProjectDetailView: View {
    @Environment(WorkshopStore.self) private var store
    @Environment(AppNavigation.self) private var navigation

    /// The project when its page was opened; only its id is used for display.
    let project: Project

    @State private var showingEdit = false
    @State private var editingItem: BOMItem?
    @State private var deletingItem: BOMItem?

    var body: some View {
        if let current = store.projects.first(where: { $0.id == project.id }) {
            page(for: current)
        } else {
            ContentUnavailableView("Project Not Found", systemImage: "folder.badge.questionmark",
                description: Text("It is no longer in your data files."))
                .navigationTitle(project.name)
        }
    }

    private func page(for project: Project) -> some View {
        let items = store.bomItems(for: project)

        return List {
            Section("Info") {
                if let type = project.effectType {
                    LabeledContent("Effect type", value: displayName(type))
                }
                LabeledContent("Status", value: displayName(project.status))
                if let description = project.description {
                    Text(description).textSelection(.enabled)
                }
            }

            // Without the inventory every part would look missing.
            if store.summary != nil && !items.isEmpty {
                shoppingSection(for: project, items: items)
            }

            Section("Parts List (\(items.count))") {
                if !items.isEmpty {
                    let levels = BuildAnalyzer.availability(of: items, components: store.components)
                    ForEach(items) { row(for: $0, level: levels[$0.id]) }
                } else if store.summary == nil {
                    Text("Some data files could not be loaded. Choose View > Refresh to try again.")
                        .foregroundStyle(.secondary)
                } else {
                    HStack {
                        Text("No parts yet").foregroundStyle(.secondary)
                        Spacer()
                        Button("Add Part…") { navigation.adding = .projectPart }
                    }
                }
            }

            if let notes = project.notes {
                Section("Design Notes") {
                    Text(notes).textSelection(.enabled)
                }
            }
        }
        .navigationTitle(project.name)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Edit Project", systemImage: "pencil") { showingEdit = true }
                    .help("Edit the name, status and notes")
                Button("Add Part", systemImage: "plus") { navigation.adding = .projectPart }
                    .help("Add a part to this project (⌘N)")
            }
        }
        .sheet(isPresented: $showingEdit) { ProjectFormView(editing: project) }
        .sheet(isPresented: navigation.isAdding(.projectPart)) { BOMItemFormView(project: project) }
        .sheet(item: $editingItem) { BOMItemFormView(project: project, editing: $0) }
        .confirmationDialog(
            "Remove “\(deletingItem.map(name(of:)) ?? "")” from the parts list?",
            isPresented: Binding(get: { deletingItem != nil }, set: { if !$0 { deletingItem = nil } }),
            titleVisibility: .visible,
            presenting: deletingItem
        ) { item in
            Button("Remove", role: .destructive) {
                Task { await store.perform { try await store.deleteBOMItem(item) } }
            }
        } message: { _ in
            Text("Your inventory does not change. This can't be undone.")
        }
    }

    private func name(of item: BOMItem) -> String {
        [item.reference, item.value].compactMap { $0 }.joined(separator: " ")
    }

    // MARK: – Parts list

    private func row(for item: BOMItem, level: PartAvailability?) -> some View {
        HStack {
            Text("\(item.quantity) ×")
                .monospacedDigit()
                .frame(minWidth: 40, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.value).fontWeight(.medium)
                Text([displayName(item.category), item.reference, item.notes]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if item.isOptional != 0 { Badge(text: "Optional") }
            if store.summary != nil { stockLabel(for: item, level: level) }
            Button("Edit \(name(of: item))", systemImage: "pencil") { editingItem = item }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Edit this part")
        }
        .contextMenu {
            Button("Edit…") { editingItem = item }
            Divider()
            Button("Remove…", role: .destructive) { deletingItem = item }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Remove", systemImage: "trash", role: .destructive) { deletingItem = item }
        }
    }

    @ViewBuilder
    private func stockLabel(for item: BOMItem, level: PartAvailability?) -> some View {
        if let level {
            if level.isEnough {
                StockLabel(text: "\(level.onHand) in stock", level: .enough)
            } else if level.onHand >= item.quantity {
                // Enough for this row alone, so a plain "3 in stock" would look wrong.
                StockLabel(text: "\(level.onHand) in stock, shared", level: .short)
                    .help("Other rows use the same stock, and there is not enough for all of them")
            } else {
                StockLabel(text: level.onHand == 0 ? "None in stock" : "Only \(level.onHand) in stock",
                           level: .short)
            }
        } else {
            StockLabel(text: "Not in inventory", level: .none)
        }
    }

    // MARK: – Shopping list

    private func shoppingSection(for project: Project, items: [BOMItem]) -> some View {
        let list = BuildAnalyzer.shoppingList(
            for: items, components: store.components, listings: store.supplierListings)

        return Section("Shopping List (\(list.lines.count))") {
            if list.lines.isEmpty {
                Text("Nothing to buy. You have every required part.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(list.lines) { line in
                    HStack {
                        Text("\(line.quantity) ×")
                            .monospacedDigit()
                            .frame(minWidth: 40, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.value).fontWeight(.medium)
                            Text(([displayName(line.category)] + line.references).joined(separator: " · "))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        price(of: line)
                    }
                }
                HStack {
                    if let total = list.total {
                        Text("Total \(total.amount.formatted(.currency(code: total.currency)))")
                            .font(.headline)
                    }
                    if list.unpricedCount > 0 {
                        Text("\(list.unpricedCount) without a saved price")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Copy List") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(list.text(title: project.name), forType: .string)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func price(of line: ShoppingLine) -> some View {
        if let listing = line.listing, let cost = line.cost {
            VStack(alignment: .trailing, spacing: 2) {
                Text(Money.format(cost, currency: listing.currency)).monospacedDigit()
                if let name = store.suppliers.first(where: { $0.id == listing.supplierId })?.name {
                    Text(name).font(.callout).foregroundStyle(.secondary)
                }
            }
        } else {
            Text("No saved price").font(.callout).foregroundStyle(.secondary)
        }
    }
}
