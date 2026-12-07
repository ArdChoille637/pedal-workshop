// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import AppKit
import SwiftUI
import WorkshopCore

public struct ProjectsView: View {
    @Environment(WorkshopStore.self) var store
    @State private var showingAdd = false

    public init() {}

    public var body: some View {
        Group {
            if store.projects.isEmpty && store.isLoading {
                ProgressView("Loading projects…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.projects.isEmpty {
                ContentUnavailableView("No projects", systemImage: "folder",
                    description: Text("Tap + to create your first pedal project."))
            } else {
                List(store.projects) { project in
                    ProjectListItem(project: project)
                }
            }
        }
        .navigationTitle("Projects")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingAdd = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showingAdd) {
            ProjectFormView()
                .environment(store)
        }
        .refreshable { await store.loadProjects() }
        .task { if store.projects.isEmpty { await store.loadProjects() } }
    }
}

// MARK: – Project List Item (owns edit/delete state for swipe + context menu)

private struct ProjectListItem: View {
    @Environment(WorkshopStore.self) var store
    let project: Project
    @State private var showingEdit = false
    @State private var showingDeleteConfirm = false

    var body: some View {
        NavigationLink(destination: ProjectDetailView(project: project)) {
            ProjectRow(project: project)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button { showingEdit = true } label: {
                Label("Edit", systemImage: "pencil")
            }.tint(.blue)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { showingDeleteConfirm = true } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .contextMenu {
            Button("Edit") { showingEdit = true }
            Divider()
            Button("Delete", role: .destructive) { showingDeleteConfirm = true }
        }
        .sheet(isPresented: $showingEdit) {
            ProjectFormView(editing: project).environment(store)
        }
        .confirmationDialog(
            "Delete \"\(project.name)\"?",
            isPresented: $showingDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                Task { await store.deleteProject(project) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This also deletes all BOM items for this project.")
        }
    }
}

// MARK: – Project Row

struct ProjectRow: View {
    let project: Project

    var statusColor: Color {
        switch project.status {
        case "design":         return .blue
        case "prototype":      return .purple
        case "parts_sourcing": return .yellow
        case "production":     return .green
        case "complete":       return .teal
        case "archived":       return .gray
        default:               return .gray
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(project.name).font(.headline)
                Spacer()
                Text(project.status.replacingOccurrences(of: "_", with: " "))
                    .font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(statusColor.opacity(0.15))
                    .foregroundStyle(statusColor)
                    .clipShape(Capsule())
            }
            if let et = project.effectType {
                Text(et).font(.caption).foregroundStyle(.indigo)
            }
            if let desc = project.description {
                Text(desc).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: – Project Detail

struct ProjectDetailView: View {
    @Environment(WorkshopStore.self) var store
    let project: Project
    @State private var bomItems: [BOMItem] = []
    @State private var loading = true
    @State private var showingAddBOM = false
    @State private var editingItem: BOMItem?

    var body: some View {
        List {
            Section("Info") {
                if let et = project.effectType {
                    LabeledContent("Effect Type", value: et)
                }
                LabeledContent("Status",
                    value: project.status.replacingOccurrences(of: "_", with: " "))
                if let desc = project.description {
                    Text(desc).foregroundStyle(.secondary)
                }
            }

            if !loading && !bomItems.isEmpty {
                shoppingSection
            }

            Section("Bill of Materials (\(bomItems.count))") {
                if loading {
                    ProgressView()
                } else if bomItems.isEmpty {
                    Text("No BOM items").foregroundStyle(.secondary)
                } else {
                    let levels = BuildAnalyzer.availability(of: bomItems, components: store.components)
                    ForEach(bomItems) { item in
                        HStack {
                            if let ref = item.reference {
                                Text(ref)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 40, alignment: .leading)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.value)
                                    .font(.system(.body, design: .monospaced))
                                Text(item.category).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            bomStatusView(levels[item.id])
                            Button {
                                editingItem = item
                            } label: {
                                Image(systemName: "pencil")
                            }
                            .buttonStyle(.borderless)
                            .help("Edit this item")
                        }
                        .contextMenu {
                            Button("Edit…") { editingItem = item }
                            Button("Delete", role: .destructive) { delete(item) }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                delete(item)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }

            if let notes = project.notes, !notes.isEmpty {
                Section("Design Notes") {
                    Text(notes).font(.body).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(project.name)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingAddBOM = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showingAddBOM) {
            BOMItemFormView(project: project)
                .environment(store)
                .onDisappear {
                    Task { await reloadBOM() }
                }
        }
        .sheet(item: $editingItem) { item in
            BOMItemFormView(project: project, editing: item)
                .environment(store)
                .onDisappear {
                    Task { await reloadBOM() }
                }
        }
        .task {
            await reloadBOM()
        }
    }

    @ViewBuilder
    private var shoppingSection: some View {
        let list = BuildAnalyzer.shoppingList(
            for: bomItems, components: store.components, listings: store.supplierListings)

        Section("Shopping List (\(list.lines.count))") {
            if list.lines.isEmpty {
                Text("Nothing to buy. You have every required part.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(list.lines) { line in
                    HStack {
                        Text("\(line.quantity) ×")
                            .font(.system(.body, design: .monospaced))
                            .frame(width: 40, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.value).font(.system(.body, design: .monospaced))
                            Text(([line.category] + line.references).joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        priceView(line)
                    }
                }
                HStack {
                    if let total = list.total {
                        Text("Total \(total.amount.formatted(.currency(code: total.currency)))")
                            .font(.headline)
                    }
                    if list.unpricedCount > 0 {
                        Text("\(list.unpricedCount) without a saved price")
                            .font(.caption).foregroundStyle(.secondary)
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
    private func priceView(_ line: ShoppingLine) -> some View {
        if let listing = line.listing, let cost = line.cost {
            VStack(alignment: .trailing, spacing: 2) {
                Text(cost.formatted(.currency(code: listing.currency)))
                    .font(.system(.body, design: .monospaced))
                if let name = store.suppliers.first(where: { $0.id == listing.supplierId })?.name {
                    Text(name).font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            Text("no saved price").font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private func delete(_ item: BOMItem) {
        Task {
            await store.deleteBOMItem(item)
            await reloadBOM()
        }
    }

    private func reloadBOM() async {
        loading = true
        bomItems = await store.bomItems(for: project)
        loading = false
    }

    @ViewBuilder
    private func bomStatusView(_ level: PartAvailability?) -> some View {
        if let level {
            HStack(spacing: 4) {
                Circle()
                    .fill(level.isEnough ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text("\(level.onHand)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(level.isEnough ? .green : .orange)
            }
        } else {
            Text("not in inventory").font(.caption2).foregroundStyle(.tertiary)
        }
    }
}
