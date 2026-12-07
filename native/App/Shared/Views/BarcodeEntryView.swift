// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import AppKit
import SwiftUI
import WorkshopCore

private struct ScannedItem: Identifiable {
    enum Progress { case pending, applying, applied }

    let id = UUID()
    let barcode: ParsedBarcode
    /// Inventory parts the code may mean. With more than one, the user chooses.
    var candidates: [Component.ID] = []
    var componentId: Component.ID?
    var quantity: Int
    var progress = Progress.pending
    var error: String?

    /// Still holds stock that is not in the inventory. An unreadable code has nothing to add.
    var isOpen: Bool { progress != .applied && barcode.problem == nil }
    var canApply: Bool { progress == .pending && componentId != nil }
}

/// Adds stock from a USB scanner (which types like a keyboard) or typed part numbers.
struct BarcodeEntryView: View {
    @Environment(WorkshopStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var input = ""
    @State private var items: [ScannedItem] = []
    @State private var addingNew: ScannedItem?
    @State private var confirmingClose = false
    @FocusState private var scanFieldFocused: Bool

    private var readyCount: Int { items.count(where: \.canApply) }
    private var openCount: Int { items.count(where: \.isOpen) }

    // No default button in this sheet, because the scanner's Return would press
    // it. A sheet's primary toolbar action is one, so Apply All is in the content.
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                scanField
                Divider()
                if items.isEmpty {
                    ContentUnavailableView("Ready to Scan", systemImage: "barcode.viewfinder",
                        description: Text("DigiKey and Mouser bag labels fill in the part number and quantity."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List($items) { $item in
                        ScannedItemRow(
                            store: store,
                            item: $item,
                            onApply: { Task { await apply(item.id) } },
                            onAddNew: { addingNew = item },
                            onRemove: { items.removeAll { $0.id == item.id } },
                            refocus: { scanFieldFocused = true })
                    }
                }
            }
            .navigationTitle("Scan Barcodes")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        if openCount == 0 { dismiss() } else { confirmingClose = true }
                    }
                }
            }
        }
        .frame(width: 640, height: 520)
        .onAppear { scanFieldFocused = true }
        .interactiveDismissDisabled(openCount > 0)
        .sheet(item: $addingNew, onDismiss: { scanFieldFocused = true }) { item in
            ComponentFormView(adding: ComponentForm(barcode: item.barcode, quantity: item.quantity)) { new in
                update(item.id) {
                    $0.componentId = new.id
                    $0.error = nil
                    $0.progress = .applied
                }
                // A second bag of the same part must not add it again.
                for other in items where other.isOpen && other.componentId == nil { match(other.id) }
            }
        }
        .confirmationDialog(
            "\(openCount) scan\(openCount == 1 ? " is" : "s are") not in your inventory yet",
            isPresented: $confirmingClose, titleVisibility: .visible
        ) {
            if readyCount > 0 {
                Button("Apply \(readyCount) and Close") {
                    Task { if await applyAll() { dismiss() } }
                }
            }
            Button("Discard Scans", role: .destructive) { dismiss() }
            Button("Keep Scanning", role: .cancel) { scanFieldFocused = true }
        } message: {
            if readyCount > 0, openCount > readyCount {
                Text("\(openCount - readyCount) without a matching part will be discarded.")
            }
        }
    }

    private var scanField: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Scan or type a part number or value", text: $input)
                    .textFieldStyle(.roundedBorder)
                    .focused($scanFieldFocused)
                    .onSubmit(scan)
                Button("Add", action: scan)
                    .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack {
                Text("Click this field before scanning.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Apply All (\(readyCount))") { Task { await applyAll() } }
                    .disabled(readyCount == 0)
            }
        }
        .padding()
    }

    private func scan() {
        let code = input.trimmingCharacters(in: .whitespaces)
        input = ""
        scanFieldFocused = true
        guard !code.isEmpty else { return }
        let barcode = BarcodeParser.parse(code)
        let item = ScannedItem(barcode: barcode, quantity: barcode.quantity)
        items.insert(item, at: 0)
        match(item.id)
    }

    private func update(_ id: ScannedItem.ID, _ change: (inout ScannedItem) -> Void) {
        if let index = items.firstIndex(where: { $0.id == id }) { change(&items[index]) }
    }

    private func match(_ id: ScannedItem.ID) {
        update(id) {
            $0.candidates = $0.barcode.matches(in: store.components).map(\.id)
            $0.componentId = $0.candidates.count == 1 ? $0.candidates[0] : nil
        }
    }

    /// Returns false if the stock was not saved; the row then says why.
    @discardableResult
    private func apply(_ id: ScannedItem.ID) async -> Bool {
        guard let item = items.first(where: { $0.id == id }), item.canApply else { return false }
        scanFieldFocused = true
        guard let component = store.components.first(where: { $0.id == item.componentId }) else {
            update(id) { $0.error = "This part is no longer in your inventory." }
            return false
        }
        update(id) { $0.progress = .applying; $0.error = nil }
        do {
            try await store.adjustQuantity(component: component, delta: item.quantity)
            update(id) { $0.progress = .applied }
            return true
        } catch {
            update(id) { $0.progress = .pending; $0.error = error.localizedDescription }
            return false
        }
    }

    @discardableResult
    private func applyAll() async -> Bool {
        var allSaved = true
        for id in items.filter(\.canApply).map(\.id) where await !apply(id) { allSaved = false }
        return allSaved
    }
}

private struct ScannedItemRow: View {
    let store: WorkshopStore
    @Binding var item: ScannedItem
    let onApply: () -> Void
    let onAddNew: () -> Void
    let onRemove: () -> Void
    let refocus: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.barcode.displayLabel).fontWeight(.medium).lineLimit(1)
                    if let supplier = item.barcode.supplier { Badge(text: supplier) }
                }
                status.font(.callout).foregroundStyle(.secondary)
                if let error = item.error { InlineError(message: error) }
            }
            Spacer()
            if item.progress == .applied {
                StockLabel(text: "Added \(item.quantity)", level: .enough)
            } else {
                if item.barcode.problem == nil { controls }
                Button("Remove Scan", systemImage: "xmark", action: onRemove)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Remove this scan from the list")
            }
        }
        .padding(.vertical, 4)
        .disabled(item.progress == .applying)
    }

    @ViewBuilder
    private var status: some View {
        if let problem = item.barcode.problem {
            Text(problem.message)
        } else if let part = store.components.first(where: { $0.id == item.componentId }) {
            Text("\(name(part)) · \(part.quantity) in stock")
        } else if item.candidates.count > 1 {
            Text("\(item.candidates.count) parts match. Choose one.")
        } else {
            Text("Not in your inventory")
        }
    }

    @ViewBuilder
    private var controls: some View {
        ScanQuantityField(quantity: $item.quantity, refocus: refocus)
        if item.componentId != nil {
            Button("Apply", action: onApply)
        } else if item.candidates.count > 1 {
            Menu("Choose Part") {
                ForEach(store.components.filter { item.candidates.contains($0.id) }) { part in
                    Button(name(part)) { item.componentId = part.id; refocus() }
                }
                Divider()
                Button("Add New…", action: onAddNew)
            }
            .fixedSize()
        } else {
            Button("Add New…", action: onAddNew)
        }
    }

    private func name(_ part: Component) -> String {
        [part.displayValue, displayName(part.category), part.package, part.location]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// A quantity that survives a scan landing in it: the scanner types wherever
/// the cursor is, so text that is no valid quantity restores the old number.
private struct ScanQuantityField: View {
    @Binding var quantity: Int
    let refocus: () -> Void

    @State private var text = ""
    @State private var quantityBeforeTyping = 1
    @FocusState private var focused: Bool

    private let range = 1...Component.maxQuantity
    private var typed: Int? { Int(text).flatMap { range.contains($0) ? $0 : nil } }

    var body: some View {
        HStack(spacing: 4) {
            TextField("Quantity to add", text: $text)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 64)
                .focused($focused)
                .onSubmit {
                    if typed == nil { NSSound.beep() }
                    text = "\(quantity)"
                    refocus()
                }
            Stepper("Quantity to add", value: $quantity, in: range)
                .labelsHidden()
        }
        .onAppear { text = "\(quantity)" }
        .onChange(of: text) { if focused { quantity = typed ?? quantityBeforeTyping } }
        .onChange(of: focused) {
            if focused { quantityBeforeTyping = quantity } else { text = "\(quantity)" }
        }
        .onChange(of: quantity) {
            // A stepper click; while typing, the text is already right.
            if typed != quantity, !focused || typed != nil { text = "\(quantity)" }
        }
    }
}
