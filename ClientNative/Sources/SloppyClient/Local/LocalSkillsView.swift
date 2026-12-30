#if os(iOS)
import SwiftUI
import SloppyLocalAgent
import UniformTypeIdentifiers

struct LocalSkillsView: View {
    let model: LocalWorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var draft: SkillDraft?
    @State private var importing = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if !model.permissions.enabled.contains(.skills) {
                    Section {
                        Button("Enable skills") { model.setCapability(.skills, enabled: true) }
                    } footer: { Text("Skills are disabled for this agent on this device.") }
                }
                Section {
                    Button("Import SKILL.md", systemImage: "square.and.arrow.down") { importing = true }
                    Button("New skill", systemImage: "plus") {
                        draft = SkillDraft(text: "---\nname: my-skill\ndescription: When to use this skill\n---\n\n")
                    }
                    .accessibilityIdentifier("local-new-skill")
                } footer: {
                    Text("Select a skill to use it for the next message. The agent can also find and read enabled skills as needed.")
                }
                if let error { Text(error).foregroundStyle(.red) }
                skillSection("Personal", builtIn: false)
                skillSection("Built in", builtIn: true)
            }
            .searchable(text: $query, prompt: "Search skills")
            .navigationTitle("Skills")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .text, .data]) { result in
                do { draft = SkillDraft(text: try readLocalText(result.get(), limit: 18_000)) }
                catch { self.error = error.localizedDescription }
            }
            .sheet(item: $draft) { value in
                SkillEditor(model: model, text: value.text)
            }
        }
    }

    @ViewBuilder private func skillSection(_ name: String, builtIn: Bool) -> some View {
        let skills = model.skills.filter {
            $0.isBuiltIn == builtIn && (query.isEmpty || ($0.name + " " + $0.summary).localizedCaseInsensitiveContains(query))
        }
        if !skills.isEmpty {
            Section(name) {
                ForEach(skills) { skill in
                    NavigationLink {
                        SkillDetails(model: model, skill: skill, close: { dismiss() })
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(skill.name).font(.headline)
                                if model.selectedSkill == skill.name { Image(systemName: "checkmark") }
                                if model.permissions.disabledSkills.contains(skill.name) {
                                    Text("Off").foregroundStyle(.secondary)
                                }
                            }
                            Text(skill.summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                        }
                    }
                    .accessibilityIdentifier("local-skill-" + skill.name)
                }
            }
        }
    }

    private struct SkillDraft: Identifiable {
        let id = UUID()
        let text: String
    }
}

private struct SkillDetails: View {
    let model: LocalWorkspaceModel
    let skill: LocalSkill
    let close: () -> Void
    @State private var removing = false
    @State private var error: String?

    var body: some View {
        List {
            Section {
                Toggle("Available to agent", isOn: Binding(
                    get: { !model.permissions.disabledSkills.contains(skill.name) },
                    set: { model.setSkill(skill.name, enabled: $0) }
                ))
                Button("Use in chat", systemImage: "bubble.left") {
                    model.selectedSkill = skill.name
                    model.showsDetail = true
                    close()
                }
                .disabled(!model.permissions.enabled.contains(.skills) || model.permissions.disabledSkills.contains(skill.name))
                .accessibilityIdentifier("local-apply-skill")
                if !skill.isBuiltIn {
                    Button("Remove skill", role: .destructive) { removing = true }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            Section("Instructions") {
                Text(verbatim: skill.markdown).font(.callout).textSelection(.enabled)
            }
        }
        .navigationTitle(skill.name)
        .confirmationDialog("Remove this skill?", isPresented: $removing) {
            Button("Remove", role: .destructive) {
                Task {
                    do {
                        try await model.library?.uninstall(skill)
                        if model.selectedSkill == skill.name { model.selectedSkill = nil }
                        try await model.reload()
                        model.requestSync()
                        close()
                    } catch { self.error = error.localizedDescription }
                }
            }
        } message: { Text("This also removes the skill from synced devices.") }
    }
}

private struct SkillEditor: View {
    let model: LocalWorkspaceModel
    @State var text: String
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .font(.body.monospaced())
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .frame(minHeight: 260)
                        .accessibilityIdentifier("local-skill-document")
                } footer: {
                    Text("Review these instructions. They can be sent to ChatGPT and will sync with the agent. Leave out passwords, API keys and private data.")
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Skill instructions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Install") {
                        guard let id = model.selectedID else { return }
                        Task {
                            do {
                                try await model.save(.skill(LocalSkill(agentID: id, markdown: text)))
                                dismiss()
                            } catch { self.error = error.localizedDescription }
                        }
                    }
                }
            }
        }
    }
}
#endif
