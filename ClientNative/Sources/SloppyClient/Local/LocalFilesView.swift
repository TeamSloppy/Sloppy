#if os(iOS)
import SwiftUI
import SloppyLocalAgent
import UniformTypeIdentifiers

func readLocalText(_ url: URL, limit: Int) throws -> String {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let properties = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
    guard properties.isRegularFile == true, properties.isSymbolicLink != true else { throw LocalToolError.notText }
    guard (properties.fileSize ?? .max) <= limit else { throw LocalToolError.tooLarge }
    let bytes = try Data(contentsOf: url)
    guard bytes.count <= limit, !bytes.contains(0), let text = String(data: bytes, encoding: .utf8) else {
        throw LocalToolError.notText
    }
    return text
}

struct LocalFilesView: View {
    let model: LocalWorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var generation = UUID()
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("Import text file", systemImage: "square.and.arrow.down") { importing = true }
                } footer: {
                    Text("Only this agent’s files are visible to its file tools. File contents may be sent to ChatGPT. Files stay on this device. UTF-8, up to 512 KB per file.")
                }
                if let error { Text(error).foregroundStyle(.red) }
                LocalDirectory(model: model, path: ".").id(generation)
            }
            .navigationTitle("Agent files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.text, .data]) { result in
                guard let id = model.selectedID else { return }
                Task {
                    do {
                        let url = try result.get()
                        let content = try readLocalText(url, limit: 512 * 1024)
                        try await model.library?.importText(content, name: url.lastPathComponent, agentID: id)
                        error = nil
                        generation = UUID()
                    } catch { self.error = error.localizedDescription }
                }
            }
        }
    }
}

private struct LocalDirectory: View {
    let model: LocalWorkspaceModel
    let path: String
    @State private var files: [LocalAgentFile] = []
    @State private var error: String?
    @State private var removing: LocalAgentFile?

    var body: some View {
        Section {
            if files.isEmpty { Text("No files yet").foregroundStyle(.secondary) }
            ForEach(files) { file in
                if file.directory {
                    NavigationLink {
                        List { LocalDirectory(model: model, path: file.path) }
                            .navigationTitle(file.url.lastPathComponent)
                    } label: { Label(file.url.lastPathComponent, systemImage: "folder") }
                } else {
                    NavigationLink {
                        LocalFilePreview(model: model, file: file)
                    } label: { Label(file.url.lastPathComponent, systemImage: "doc.text") }
                    .swipeActions { Button("Delete", role: .destructive) { removing = file } }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .task { await load() }
        .confirmationDialog("Delete this file?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { file in
            Button("Delete", role: .destructive) {
                guard let id = model.selectedID else { return }
                Task {
                    do {
                        try await model.library?.deleteFile(file, agentID: id)
                        await load()
                    } catch { self.error = error.localizedDescription }
                }
            }
        } message: { file in Text(file.path) }
    }

    private func load() async {
        guard let id = model.selectedID else { return }
        do { files = try await model.library?.files(for: id, path: path) ?? [] }
        catch { self.error = error.localizedDescription }
    }
}

private struct LocalFilePreview: View {
    let model: LocalWorkspaceModel
    let file: LocalAgentFile
    @State private var content = ""

    var body: some View {
        ScrollView { Text(verbatim: content).textSelection(.enabled).padding() }
            .navigationTitle(file.url.lastPathComponent)
            .toolbar { ShareLink(item: file.url) }
            .task {
                guard let id = model.selectedID else { return }
                do { content = try await model.library?.fileText(file.path, agentID: id) ?? "" }
                catch { content = error.localizedDescription }
            }
    }
}
#endif
