// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import SwiftUI
import WorkshopCore

struct DashboardView: View {
    @Environment(WorkshopStore.self) private var store
    @Environment(AppNavigation.self) private var navigation

    var body: some View {
        Group {
            if let summary = store.summary, let tiers = store.buildTiers {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        cards(summary)
                        if store.projects.isEmpty {
                            noProjects
                        } else {
                            tier("Ready to Build", detail: "Every required part is in stock",
                                 symbol: "checkmark.circle.fill", tint: .green, projects: tiers.ready)
                            tier("Almost Ready", detail: "1–3 parts missing",
                                 symbol: "cart.circle.fill", tint: .orange, projects: tiers.arna13)
                            tier("Needs Parts", detail: "4 or more parts missing",
                                 symbol: "shippingbox.circle.fill", tint: .secondary, projects: tiers.arna4Plus)
                        }
                    }
                    .padding(20)
                }
            } else {
                ContentUnavailableView {
                    Label("Dashboard Not Available", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Inventory, projects or parts lists could not be loaded.")
                } actions: {
                    Button("Refresh") { refresh() }
                }
            }
        }
        .navigationTitle("Dashboard")
        .toolbar {
            Button("Refresh", systemImage: "arrow.clockwise") { refresh() }
                .help("Read the data files again (⌘R)")
        }
    }

    private func refresh() {
        Task { await store.refresh() }
    }

    private func cards(_ s: DashboardSummary) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
            StatCard(value: s.totalComponents, label: "Parts on Hand") { openInventory() }
            StatCard(value: s.totalUniqueParts, label: "Different Parts") { openInventory() }
            StatCard(value: s.lowStockCount, label: "Low Stock", isWarning: s.lowStockCount > 0) {
                openInventory(lowStockOnly: true)
            }
            StatCard(value: s.totalProjects, label: "Projects") { navigation.open(.projects) }
            StatCard(value: s.activeBuilds, label: "Active Builds") { navigation.open(.projects) }
            StatCard(value: s.readyToBuild, label: "Ready to Build") { navigation.open(.projects) }
        }
    }

    /// Clears an old search, so the list shows what the card counted.
    private func openInventory(lowStockOnly: Bool = false) {
        store.componentSearch = ""
        store.componentCategory = ""
        navigation.open(.inventory, lowStockOnly: lowStockOnly)
    }

    private var noProjects: some View {
        ContentUnavailableView {
            Label("No Projects", systemImage: "folder")
        } description: {
            Text("Add a pedal project to see which parts you still need.")
        } actions: {
            Button("New Project…") {
                navigation.open(.projects)
                navigation.adding = .project
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func tier(_ title: String, detail: String, symbol: String, tint: Color,
                      projects: [ProjectBuildStatus]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(tint) }
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            if projects.isEmpty {
                Text("None right now").foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(projects) { status in
                        if status.id != projects.first?.id { Divider().padding(.leading, 12) }
                        if let project = store.projects.first(where: { $0.id == status.projectId }) {
                            NavigationLink(value: project) { ProjectTierRow(status: status) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                .background(.background.secondary, in: .rect(cornerRadius: 10))
            }
        }
    }
}

private struct StatCard: View {
    let value: Int
    let label: String
    var isWarning = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(value, format: .number)
                        .font(.title.weight(.semibold))
                        .monospacedDigit()
                    if isWarning {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                    }
                }
                Text(label).font(.callout).foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: .rect(cornerRadius: 10))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

private struct ProjectTierRow: View {
    let status: ProjectBuildStatus

    private var missing: String {
        let parts = status.missingParts
        let names = parts.prefix(6).map { "\($0.shortfall) × \($0.value)" }.joined(separator: ", ")
        return "Missing: " + names + (parts.count > 6 ? ", and \(parts.count - 6) more" : "")
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(status.projectName).fontWeight(.medium)
                    if let type = status.effectType { Badge(text: displayName(type)) }
                }
                if !status.missingParts.isEmpty {
                    Text(missing).font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text("\(status.bomCount) part\(status.bomCount == 1 ? "" : "s")")
                .font(.callout).foregroundStyle(.secondary)
            Image(systemName: "chevron.right")
                .font(.caption).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(.rect)
    }
}
