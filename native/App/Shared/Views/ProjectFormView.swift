// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import SwiftUI
import WorkshopCore

struct ProjectFormView: View {
    @Environment(WorkshopStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    /// The project being edited, or nil when adding a new one.
    private let editing: Project?

    @State private var form: ProjectForm
    @State private var saving = false
    @State private var errorMessage: String?

    private static let effectTypes = [
        "overdrive", "distortion", "fuzz", "delay", "reverb",
        "chorus", "flanger", "phaser", "compressor", "tremolo",
        "vibrato", "wah", "filter", "boost", "eq", "other",
    ]
    private static let statuses = [
        "design", "prototype", "parts_sourcing", "production", "complete", "archived",
    ]

    init(editing project: Project? = nil) {
        editing = project
        _form = State(initialValue: project.map(ProjectForm.init(from:)) ?? ProjectForm())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $form.name, prompt: Text("Green Overdrive"))
                    Picker("Effect type", selection: $form.effectType) {
                        Text("None").tag("")
                        options(Self.effectTypes, including: form.effectType)
                    }
                    Picker("Status", selection: $form.status) {
                        options(Self.statuses, including: form.status)
                    }
                }
                Section("Description") {
                    TextEditor(text: $form.description)
                        .font(.body)
                        .frame(minHeight: 70)
                        .accessibilityLabel("Description")
                }
                Section("Design Notes") {
                    TextEditor(text: $form.notes)
                        .font(.body)
                        .frame(minHeight: 100)
                        .accessibilityLabel("Design notes")
                }
                if let errorMessage {
                    Section { InlineError(message: errorMessage) }
                }
            }
            .navigationTitle(editing == nil ? "New Project" : "Edit Project")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(form.name.trimmingCharacters(in: .whitespaces).isEmpty || saving)
                }
            }
        }
        .formSheet()
    }

    /// A data file may use a keyword of its own; it stays selectable.
    private func options(_ known: [String], including current: String) -> some View {
        ForEach(current.isEmpty || known.contains(current) ? known : known + [current], id: \.self) {
            Text(displayName($0)).tag($0)
        }
    }

    private func save() {
        saving = true
        Task {
            do {
                if let editing {
                    var updated = store.projects.first { $0.id == editing.id } ?? editing
                    updated.name        = form.name
                    updated.effectType  = form.effectType.nilIfEmpty
                    updated.status      = form.status
                    updated.description = form.description.nilIfEmpty
                    updated.notes       = form.notes.nilIfEmpty
                    try await store.updateProject(updated)
                } else {
                    try await store.addProject(form)
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                saving = false
            }
        }
    }
}
