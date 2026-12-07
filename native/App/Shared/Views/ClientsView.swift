// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import SwiftUI
import WorkshopCore

/// Clients on the left, their jobs (build / repair / mod) on the right.
struct ClientsView: View {
    @Environment(WorkshopStore.self) private var store
    @Environment(AppNavigation.self) private var navigation

    @State private var selectedId: Int?
    @State private var editingClient: Client?
    @State private var deletingClient: Client?
    @State private var addingJobFor: Client?
    @State private var editingJob: Job?
    @State private var deletingJob: Job?

    var body: some View {
        Group {
            if store.clients.isEmpty && !store.clientsLoaded {
                ContentUnavailableView("Clients Not Available", systemImage: "exclamationmark.triangle",
                    description: Text("The clients file could not be loaded. Choose View > Refresh to try again."))
            } else if store.clients.isEmpty {
                ContentUnavailableView {
                    Label("No Clients", systemImage: AppSection.clients.systemImage)
                } description: {
                    Text("Add the people you build or repair pedals for.")
                } actions: {
                    Button("New Client…") { navigation.adding = .client }
                }
            } else {
                HSplitView {
                    clientList
                        .frame(minWidth: 200, idealWidth: 240, maxWidth: 340)
                    Group {
                        if let client = store.clients.first(where: { $0.id == selectedId }) {
                            detail(for: client)
                        } else {
                            ContentUnavailableView("Select a Client", systemImage: "person")
                        }
                    }
                    .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .navigationTitle("Clients")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New Client", systemImage: "plus") { navigation.adding = .client }
                    .help("Add a client (⌘N)")
            }
        }
        .sheet(isPresented: navigation.isAdding(.client)) {
            ClientSheet(existing: nil) { selectedId = $0.id }
        }
        .sheet(item: $editingClient) { ClientSheet(existing: $0) }
        .confirmationDialog(
            "Delete “\(deletingClient?.name ?? "")”?",
            isPresented: Binding(get: { deletingClient != nil }, set: { if !$0 { deletingClient = nil } }),
            titleVisibility: .visible,
            presenting: deletingClient
        ) { client in
            Button("Delete Client and Jobs", role: .destructive) {
                Task { await store.perform { try await store.deleteClient(client) } }
            }
        } message: { _ in
            Text("The client and all their jobs are deleted. This can't be undone.")
        }
    }

    private var clientList: some View {
        List(store.clients, selection: $selectedId) { client in
            let open = store.jobs.filter { $0.clientId == client.id && $0.status.isOpen }.count
            HStack {
                Text(client.name)
                Spacer()
                if open > 0 {
                    Text("\(open) open").font(.callout).foregroundStyle(.secondary)
                }
            }
            .contextMenu {
                Button("Edit…") { editingClient = client }
                Divider()
                Button("Delete…", role: .destructive) { deletingClient = client }
            }
        }
        .onDeleteCommand { deletingClient = store.clients.first { $0.id == selectedId } }
    }

    // MARK: – One client

    private func detail(for client: Client) -> some View {
        let jobs = store.jobs.filter { $0.clientId == client.id }

        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(client.name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Edit…") { editingClient = client }
                        .accessibilityLabel("Edit \(client.name)")
                }
                if let email = client.email { Label(email, systemImage: "envelope") }
                if let phone = client.phone { Label(phone, systemImage: "phone") }
                if let notes = client.notes { Text(notes).foregroundStyle(.secondary) }
            }
            .textSelection(.enabled)
            .padding()
            Divider()
            HStack {
                Text("Jobs").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("New Job…") { addingJobFor = client }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            if jobs.isEmpty {
                Group {
                    if store.jobsLoaded {
                        ContentUnavailableView("No Jobs", systemImage: "wrench.and.screwdriver",
                            description: Text("Add a build, repair or mod for this client."))
                    } else {
                        ContentUnavailableView("Jobs Not Available", systemImage: "exclamationmark.triangle",
                            description: Text("The jobs file could not be loaded. Choose View > Refresh to try again."))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(jobs) { row(for: $0) }
            }
        }
        .sheet(item: $addingJobFor) { JobSheet(client: $0) }
        .sheet(item: $editingJob) { JobSheet(client: client, existing: $0) }
        .confirmationDialog(
            "Delete “\(deletingJob?.title ?? "")”?",
            isPresented: Binding(get: { deletingJob != nil }, set: { if !$0 { deletingJob = nil } }),
            titleVisibility: .visible,
            presenting: deletingJob
        ) { job in
            Button("Delete Job", role: .destructive) {
                Task { await store.perform { try await store.deleteJob(job) } }
            }
        } message: { _ in
            Text("Its quote, deposit and notes are deleted too. This can't be undone.")
        }
    }

    private func row(for job: Job) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(job.title).fontWeight(.medium)
                Text(summary(of: job)).font(.callout).foregroundStyle(.secondary)
                if let notes = job.notes {
                    Text(notes).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            Spacer()
            Picker("Status of \(job.title)", selection: Binding(
                get: { job.status },
                set: { status in
                    var updated = job
                    updated.status = status
                    Task { await store.perform { try await store.updateJob(updated) } }
                }
            )) {
                ForEach(JobStatus.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .frame(width: 130)
            Group {
                Button("Edit \(job.title)", systemImage: "pencil") { editingJob = job }
                    .help("Edit this job")
                Button("Delete \(job.title)", systemImage: "trash", role: .destructive) { deletingJob = job }
                    .help("Delete this job")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Edit…") { editingJob = job }
            Divider()
            Button("Delete…", role: .destructive) { deletingJob = job }
        }
    }

    private func summary(of job: Job) -> String {
        var parts = [displayName(job.kind.rawValue)]
        if let project = store.projects.first(where: { $0.id == job.projectId }) { parts.append(project.name) }
        if let quote = job.quote { parts.append("Quote \(quote.formatted(.currency(code: "USD")))") }
        if let deposit = job.deposit { parts.append("Deposit \(deposit.formatted(.currency(code: "USD")))") }
        if let text = job.dueDate {
            parts.append("Due \(DueDate.date(from: text)?.formatted(date: .abbreviated, time: .omitted) ?? text)")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: – Sheets

private struct ClientSheet: View {
    @Environment(WorkshopStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    /// The client being edited, or nil when adding a new one.
    private let existing: Client?
    private let onAdded: (Client) -> Void

    @State private var form: ClientForm
    @State private var saving = false
    @State private var errorMessage: String?

    init(existing: Client?, onAdded: @escaping (Client) -> Void = { _ in }) {
        self.existing = existing
        self.onAdded = onAdded
        _form = State(initialValue: existing.map(ClientForm.init(from:)) ?? ClientForm())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $form.name)
                    TextField("Email", text: $form.email)
                    TextField("Phone", text: $form.phone)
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
            .navigationTitle(existing == nil ? "New Client" : "Edit Client")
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
        .formSheet(height: 400)
    }

    private func save() {
        saving = true
        Task {
            do {
                if let existing {
                    let current = store.clients.first { $0.id == existing.id } ?? existing
                    try await store.updateClient(form.applied(to: current))
                } else {
                    onAdded(try await store.addClient(form))
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                saving = false
            }
        }
    }
}

private struct JobSheet: View {
    @Environment(WorkshopStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    private let client: Client
    /// The job being edited, or nil when adding a new one.
    private let existing: Job?

    @State private var form: JobForm
    // Amounts are text, because a number field silently drops "$125".
    @State private var quote: String
    @State private var deposit: String
    @State private var hasDueDate: Bool
    @State private var dueDate: Date
    @State private var saving = false
    @State private var errorMessage: String?

    init(client: Client, existing: Job? = nil) {
        self.client = client
        self.existing = existing
        let form = existing.map(JobForm.init(from:)) ?? JobForm()
        let saved = DueDate.date(from: form.dueDate)
        _form = State(initialValue: form)
        _quote = State(initialValue: Self.text(for: form.quote))
        _deposit = State(initialValue: Self.text(for: form.deposit))
        _hasDueDate = State(initialValue: saved != nil)
        _dueDate = State(initialValue: saved ?? .now)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $form.title, prompt: Text("Fuzz Face build"))
                    Picker("Type", selection: $form.kind) {
                        ForEach(JobKind.allCases, id: \.self) { Text(displayName($0.rawValue)).tag($0) }
                    }
                    Picker("Pedal project", selection: $form.projectId) {
                        Text("None").tag(Int?.none)
                        ForEach(store.projects) { Text($0.name).tag(Int?.some($0.id)) }
                        if let id = form.projectId, !store.projects.contains(where: { $0.id == id }) {
                            Text("Missing project").tag(Int?.some(id))
                        }
                    }
                }
                Section {
                    amountField("Quote", text: $quote)
                    amountField("Deposit", text: $deposit)
                }
                Section {
                    Toggle("Due date", isOn: $hasDueDate)
                    if hasDueDate {
                        DatePicker("Due", selection: $dueDate, displayedComponents: .date)
                    } else if hasUnreadableDueDate {
                        Text("Saved due date: “\(form.dueDate)”").foregroundStyle(.secondary)
                    }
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
            .navigationTitle(existing == nil ? "New Job for \(client.name)" : "Edit Job")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(form.title.trimmingCharacters(in: .whitespaces).isEmpty
                                  || !isValid(quote) || !isValid(deposit) || saving)
                }
            }
        }
        .formSheet(height: 580)
    }

    // MARK: – Amounts

    @ViewBuilder
    private func amountField(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text, prompt: Text("$0.00"))
        if !isValid(text.wrappedValue) {
            InlineError(message: "Enter an amount such as 125 or $125.50.")
        }
    }

    private static func text(for amount: Double?) -> String {
        amount?.formatted(.number.grouping(.never).locale(Locale(identifier: "en_US_POSIX"))) ?? ""
    }

    private func isBlank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespaces).isEmpty }

    private func isValid(_ text: String) -> Bool {
        isBlank(text) || Money.parse(text, currency: "USD") != nil
    }

    // MARK: – Saving

    /// Older versions stored any text as the due date. It is kept until a date is set.
    private var hasUnreadableDueDate: Bool {
        !form.dueDate.isEmpty && DueDate.date(from: form.dueDate) == nil
    }

    private func save() {
        saving = true
        var form = form
        form.quote = Money.parse(quote, currency: "USD")
        form.deposit = Money.parse(deposit, currency: "USD")
        if hasDueDate {
            form.dueDate = DueDate.text(from: dueDate)
        } else if !hasUnreadableDueDate {
            form.dueDate = ""
        }
        Task {
            do {
                if let existing {
                    let current = store.jobs.first { $0.id == existing.id } ?? existing
                    // The status is changed in the job list, not here.
                    form.status = current.status
                    try await store.updateJob(form.applied(to: current))
                } else {
                    try await store.addJob(form, for: client)
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                saving = false
            }
        }
    }
}
