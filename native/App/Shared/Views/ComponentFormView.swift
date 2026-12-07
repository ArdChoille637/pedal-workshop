// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import SwiftUI
import WorkshopCore

struct ComponentFormView: View {
    @Environment(WorkshopStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    /// The part being edited, or nil when adding a new one.
    private let editing: Component?
    /// Called with a newly added part, after it is saved.
    private let onAdded: (Component) -> Void

    @State private var form: ComponentForm
    @State private var saving = false
    @State private var errorMessage: String?

    init(adding form: ComponentForm = ComponentForm(), onAdded: @escaping (Component) -> Void) {
        editing = nil
        self.onAdded = onAdded
        _form = State(initialValue: form)
    }

    init(editing component: Component) {
        editing = component
        onAdded = { _ in }
        _form = State(initialValue: ComponentForm(from: component))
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
                    TextField("Unit", text: $form.valueUnit, prompt: Text("Only if the value has none"))
                    TextField("Package", text: $form.package, prompt: Text("0805, TO-92"))
                }
                Section("Stock") {
                    LabeledContent("Quantity") {
                        QuantityField(title: "Quantity", value: $form.quantity, range: 0...Component.maxQuantity)
                    }
                    LabeledContent("Low stock below") {
                        QuantityField(title: "Low stock below", value: $form.minQuantity, range: 0...9999)
                    }
                    TextField("Location", text: $form.location, prompt: Text("Bin A-12"))
                }
                Section("Details") {
                    TextField("Description", text: $form.description)
                    TextField("Manufacturer", text: $form.manufacturer)
                    TextField("Part number", text: $form.mpn, prompt: Text("Manufacturer part number"))
                }
                Section("Notes") {
                    TextEditor(text: $form.notes)
                        .font(.body)
                        .frame(minHeight: 70)
                        .accessibilityLabel("Notes")
                }
                if let errorMessage {
                    Section { InlineError(message: errorMessage) }
                }
            }
            .navigationTitle(editing == nil ? "New Part" : "Edit Part")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(form.value.trimmingCharacters(in: .whitespaces).isEmpty || saving)
                }
            }
        }
        .formSheet(height: 600)
    }

    private func save() {
        saving = true
        Task {
            do {
                if let editing {
                    let current = store.components.first { $0.id == editing.id } ?? editing
                    try await store.updateComponent(form.applied(to: current))
                } else {
                    onAdded(try await store.addComponent(form))
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                saving = false
            }
        }
    }
}
