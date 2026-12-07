// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import SwiftUI
import WorkshopCore

/// Adds or edits one row of a project's parts list.
struct BOMItemFormView: View {
    @Environment(WorkshopStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    private let project: Project
    /// The row being edited, or nil when adding a new one.
    private let editing: BOMItem?

    @State private var form: BOMItemForm
    @State private var linkSearch = ""
    @State private var saving = false
    @State private var errorMessage: String?

    init(project: Project, editing: BOMItem? = nil) {
        self.project = project
        self.editing = editing
        _form = State(initialValue: editing.map(BOMItemForm.init(from:)) ?? BOMItemForm())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Category", selection: $form.category) {
                        ForEach(PartCategory.options(including: form.category), id: \.self) {
                            Text(displayName($0)).tag($0)
                        }
                    }
                    TextField("Value", text: $form.value, prompt: Text("10k, 100nF, TL072"))
                    TextField("Reference", text: $form.reference, prompt: Text("R1, C3, IC1"))
                    LabeledContent("Quantity") {
                        QuantityField(title: "Quantity", value: $form.quantity, range: 1...9999)
                    }
                    Toggle("Optional part", isOn: $form.isOptional)
                    TextField("Notes", text: $form.notes, prompt: Text("Optional"))
                }
                linkSection
                if let errorMessage {
                    Section { InlineError(message: errorMessage) }
                }
            }
            .navigationTitle(editing == nil ? "Add Part to \(project.name)" : "Edit Part")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(editing == nil ? "Add" : "Save") { save() }
                        .disabled(form.value.trimmingCharacters(in: .whitespaces).isEmpty || saving)
                }
            }
        }
        .formSheet(height: 560)
    }

    // MARK: – Inventory link

    private var linkSection: some View {
        Section {
            if let linked = store.components.first(where: { $0.id == form.componentId }) {
                HStack {
                    partLabel(linked)
                    Button("Remove Link") { form.componentId = nil }
                }
                if form.dropsLink {
                    Label("You changed the part, so saving removes this link.",
                          systemImage: "exclamationmark.triangle")
                        .font(.callout)
                }
            } else {
                TextField("Find part", text: $linkSearch, prompt: Text("Value, category or part number"))
                    .autocorrectionDisabled()
                if !linkSearch.isEmpty { matchRows }
            }
        } header: {
            Text("Inventory Link")
        } footer: {
            Text("Parts with the same category and value are found without a link. Link a part to use that exact one.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var matchRows: some View {
        let matches = store.components.filter { part in
            [part.displayValue, part.category, part.description, part.mpn]
                .contains { $0?.localizedCaseInsensitiveContains(linkSearch) ?? false }
        }
        if matches.isEmpty {
            Text("No matching parts").foregroundStyle(.secondary)
        }
        ForEach(matches.prefix(20)) { part in
            Button {
                form.link(to: part)
                linkSearch = ""
            } label: {
                partLabel(part).contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        if matches.count > 20 {
            Text("\(matches.count - 20) more. Type more to narrow the list.").foregroundStyle(.secondary)
        }
    }

    private func partLabel(_ part: Component) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(part.displayValue).fontWeight(.medium)
                Text([displayName(part.category), part.description, part.package]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(part.quantity) in stock").monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private func save() {
        saving = true
        Task {
            do {
                if let editing {
                    try await store.updateBOMItem(form.applied(to: editing))
                } else {
                    try await store.addBOMItem(form, to: project)
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                saving = false
            }
        }
    }
}
