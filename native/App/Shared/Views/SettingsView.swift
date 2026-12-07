// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import AppKit
import SwiftUI
import WorkshopCore

struct SettingsView: View {
    @Environment(WorkshopStore.self) private var store

    @State private var key = ""
    @State private var storedKey = ""
    @State private var saved = false
    @State private var errorMessage: String?
    @State private var confirmingRemoval = false

    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Form {
            Section {
                SecureField("Mouser API key", text: $key)
                HStack {
                    Link("Get a free key", destination: URL(string: "https://www.mouser.com/api-hub/")!)
                    Spacer()
                    if saved { StockLabel(text: "Saved", level: .enough) }
                    if trimmedKey.isEmpty && !storedKey.isEmpty {
                        Button("Remove Key…", role: .destructive) { confirmingRemoval = true }
                    } else {
                        Button("Save") { save() }
                            .disabled(trimmedKey == storedKey)
                    }
                }
                if let errorMessage { InlineError(message: errorMessage) }
            } header: {
                Text("Price Lookup")
            } footer: {
                Text("Required for price lookups. The key is kept in your keychain.")
            }

            Section {
                LabeledContent("Data folder") {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([store.dataDirectory])
                    }
                }
            } header: {
                Text("Data")
            } footer: {
                Text("Your inventory, projects and clients are plain JSON files. Copy this folder to back them up.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: load)
        .onChange(of: key) { if trimmedKey != storedKey { saved = false } }
        .confirmationDialog("Remove the Mouser key?", isPresented: $confirmingRemoval) {
            Button("Remove Key", role: .destructive) { save() }
        } message: {
            Text("Price lookups stop working until you add a key again.")
        }
    }

    private func load() {
        do {
            storedKey = try store.mouserAPIKey() ?? ""
            key = storedKey
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func save() {
        do {
            try store.setMouserAPIKey(trimmedKey)
            storedKey = trimmedKey
            key = storedKey
            saved = !storedKey.isEmpty
            errorMessage = nil
        } catch {
            saved = false
            errorMessage = error.localizedDescription
        }
    }
}
