// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import AppKit
import SwiftUI
import WorkshopCore

@main
struct MacApp: App {
    @State private var store = WorkshopStore.shared
    @State private var navigation = AppNavigation()

    var body: some Scene {
        // One window: the search text and open page are shared state.
        Window("Pedal Workshop", id: "main") {
            MacContentView()
                .environment(store)
                .environment(navigation)
        }
        .defaultSize(width: 1100, height: 720)
        .commands { WorkshopCommands(store: store, navigation: navigation) }

        Settings {
            SettingsView()
                .environment(store)
        }
    }
}

struct WorkshopCommands: Commands {
    let store: WorkshopStore
    let navigation: AppNavigation

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(navigation.newItem.map { "\($0.title)…" } ?? "New") {
                unlessSheetIsOpen {
                    if let item = navigation.newItem { navigation.adding = item } else { NSSound.beep() }
                }
            }
            // Never disabled: the menu updates only when opened, so after a
            // change of section the shortcut would still be off.
            .keyboardShortcut("n")

            Button("Scan Barcodes…") {
                unlessSheetIsOpen {
                    navigation.open(.inventory)
                    navigation.adding = .scan
                }
            }
            .keyboardShortcut("k")
        }
        CommandGroup(after: .sidebar) {
            Divider()
            ForEach(Array(AppSection.allCases.enumerated()), id: \.element) { index, section in
                Button(section.title) {
                    unlessSheetIsOpen { navigation.open(section) }
                }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
            }
            Divider()
            Button("Refresh") { Task { await store.refresh() } }
                .keyboardShortcut("r")
        }
    }

    /// Menu commands stay active behind a sheet. Leaving the page would close
    /// the sheet and lose what was typed in it.
    private func unlessSheetIsOpen(_ action: () -> Void) {
        if NSApp.windows.contains(where: { $0.attachedSheet != nil }) {
            NSSound.beep()
        } else {
            action()
        }
    }
}

struct MacContentView: View {
    @Environment(WorkshopStore.self) private var store
    @Environment(AppNavigation.self) private var navigation
    @State private var hasLoaded = false

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 280)
        } detail: {
            if hasLoaded {
                detail
            } else {
                ProgressView()
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .task {
            await store.loadIfNeeded()
            hasLoaded = true
        }
        .alert("Something Went Wrong", isPresented: hasError, presenting: store.error) { _ in
            Button("OK") {}
        } message: {
            Text($0)
        }
    }

    private var sidebar: some View {
        List(selection: Binding<AppSection?>(
            get: { navigation.section },
            set: { if let section = $0, section != navigation.section { navigation.open(section) } }
        )) {
            row(.dashboard)
            Section("Workshop") {
                row(.inventory)
                row(.projects)
                row(.clients)
                row(.schematics)
            }
            Section("Buying") {
                row(.suppliers)
                row(.priceLookup)
            }
        }
    }

    private func row(_ section: AppSection) -> some View {
        Label(section.title, systemImage: section.systemImage)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            // The list reports only changes; a click on the current section
            // must also return to its first page.
            .simultaneousGesture(TapGesture().onEnded { navigation.open(section) })
            .tag(section)
    }

    private var detail: some View {
        @Bindable var navigation = navigation
        return NavigationStack(path: $navigation.path) {
            Group {
                switch navigation.section {
                case .dashboard:   DashboardView()
                case .inventory:   InventoryView()
                case .projects:    ProjectsView()
                case .clients:     ClientsView()
                case .schematics:  SchematicsView()
                case .suppliers:   SuppliersView()
                case .priceLookup: PartSearchView()
                }
            }
            .navigationDestination(for: Project.self) { ProjectDetailView(project: $0) }
            .navigationDestination(for: Schematic.self) { SchematicDetailView(schematic: $0) }
        }
    }

    private var hasError: Binding<Bool> {
        Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })
    }
}
