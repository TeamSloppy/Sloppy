#if os(iOS)
import SwiftUI
import SloppyLocalAgent

struct LocalMemoryView: View {
    let model: LocalWorkspaceModel
    let agentID: UUID
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            LocalMemoryContent(model: model, agentID: agentID)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct LocalMemoryContent: View {
    let model: LocalWorkspaceModel
    let agentID: UUID
    @State private var query = ""
    @State private var editing: LocalNote?
    @State private var forgetting: LocalNote?

    private var visibleNotes: [LocalNote] {
        model.catalog.notes.filter {
            $0.agentID == agentID && (query.isEmpty || $0.text.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        List {
            Section {
                Button("Add memory", systemImage: "plus") {
                    editing = LocalNote(agentID: agentID, text: "")
                }
                .accessibilityIdentifier("local-add-memory")
            } footer: {
                Text("Saved details can be sent to your model in any chat with this agent. Removing one won’t change past messages.")
            }
            Section {
                if visibleNotes.isEmpty {
                    if query.isEmpty {
                        ContentUnavailableView("No saved memories", systemImage: "brain.head.profile",
                                               description: Text("Add a detail here or hold a message and choose Remember."))
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                }
                ForEach(visibleNotes) { note in
                    Button { editing = note } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(note.text).foregroundStyle(.primary)
                            Text(note.kind.rawValue.capitalized).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button("Forget", role: .destructive) { forgetting = note }
                    }
                    .contextMenu {
                        Button("Edit", systemImage: "pencil") { editing = note }
                        Button("Forget", systemImage: "trash", role: .destructive) { forgetting = note }
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Search memory")
        .navigationTitle("Memory")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { note in NoteEditor(model: model, note: note) }
        .confirmationDialog("Forget this memory?", isPresented: Binding(
            get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }
        ), presenting: forgetting) { note in
            Button("Forget", role: .destructive) { Task { await model.forget(note) } }
        } message: { _ in
            Text(model.sync == nil ? "This removes it from future recall." : "This removes it on every synced device.")
        }
    }
}

struct NoteEditor: View {
    let model: LocalWorkspaceModel
    @State var note: LocalNote
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What should the agent remember?", text: $note.text, axis: .vertical)
                        .lineLimit(4...12)
                        .accessibilityIdentifier("local-note")
                    Picker("Type", selection: $note.kind) {
                        ForEach(LocalNote.Kind.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                } header: {
                    Text("Memory")
                } footer: {
                    Text("\(note.text.count) / 2000 · Only save details you want to share with this agent’s model.")
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Remember")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            do {
                                try await model.save(.note(note))
                                dismiss()
                            } catch { self.error = error.localizedDescription }
                        }
                    }
                    .disabled(note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || note.text.count > 2000)
                    .accessibilityIdentifier("local-save-memory")
                }
            }
        }
    }
}

struct ProfileEditor: View {
    let model: LocalWorkspaceModel
    @State var profile: LocalProfile
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Agent") {
                    TextField("Name", text: $profile.name).accessibilityIdentifier("local-profile-name")
                    Picker("Icon", selection: $profile.symbol) {
                        ForEach(["sparkles", "leaf", "book", "tram", "globe", "pencil"], id: \.self) { icon in
                            Image(systemName: icon).tag(icon).accessibilityLabel(icon.capitalized)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                Section("Instructions") {
                    TextField("How should the agent help?", text: $profile.instructions, axis: .vertical)
                        .lineLimit(3...10)
                }
                Section("About you") {
                    TextField("Preferences", text: $profile.preferences, axis: .vertical)
                        .lineLimit(2...8)
                    TextField("Reminder for every message", text: $profile.reminder, axis: .vertical)
                        .lineLimit(1...4)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(model.catalog.profiles.contains { $0.id == profile.id } ? "Edit agent" : "New agent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            do {
                                try await model.save(.profile(profile))
                                dismiss()
                            } catch { self.error = error.localizedDescription }
                        }
                    }
                    .disabled(profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.working)
                    .accessibilityIdentifier("local-save-agent")
                }
            }
        }
    }
}
#endif
