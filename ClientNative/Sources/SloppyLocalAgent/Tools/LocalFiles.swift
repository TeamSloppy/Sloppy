import Foundation

public struct LocalAgentFile: Identifiable, Sendable {
    public var id: String { path }
    public let path: String
    public let url: URL
    public let size: Int
    public let directory: Bool
}

extension LocalLibrary {
    var filesRoot: URL { sessionsURL.deletingLastPathComponent().appendingPathComponent("files", isDirectory: true) }

    private func workspace(_ agentID: UUID) throws -> URL {
        let name = try profile(agentID).agentID
        let folder = filesRoot.appendingPathComponent(name, isDirectory: true)
        for directory in [filesRoot, folder] {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: directory.path)) != nil {
                throw LocalToolError.outsideWorkspace
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return folder
    }

    private func fileURL(_ path: String, agentID: UUID, rootAllowed: Bool = false) throws -> URL {
        let root = try workspace(agentID)
        if rootAllowed && (path == "." || path.isEmpty) { return root }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, path.utf8.count <= 512, components.count <= 12, !path.contains("\\"),
              path.rangeOfCharacter(from: .controlCharacters) == nil else { throw LocalToolError.outsideWorkspace }
        var result = root
        for component in components {
            guard !component.isEmpty, !component.hasPrefix("."), component.utf8.count < 240 else {
                throw LocalToolError.outsideWorkspace
            }
            result = result.appendingPathComponent(String(component))
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: result.path)) != nil {
                throw LocalToolError.outsideWorkspace
            }
        }
        guard result.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(
            root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        ) else { throw LocalToolError.outsideWorkspace }
        return result
    }

    public func files(for agentID: UUID, path: String = ".") throws -> [LocalAgentFile] {
        let directory = try fileURL(path, agentID: agentID, rootAllowed: true)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey]
        let children = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        )
        return try children.compactMap { url -> LocalAgentFile? in
            let values = try url.resourceValues(forKeys: keys)
            guard values.isSymbolicLink != true, values.isDirectory == true || values.isRegularFile == true else { return nil }
            let prefix = path.isEmpty || path == "." ? "" : path + "/"
            return LocalAgentFile(path: prefix + url.lastPathComponent, url: url, size: values.fileSize ?? 0,
                                  directory: values.isDirectory == true)
        }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    public func fileText(_ path: String, agentID: UUID) throws -> String {
        let url = try fileURL(path, agentID: agentID)
        guard FileManager.default.fileExists(atPath: url.path) else { throw LocalToolError.missing }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, (values.fileSize ?? .max) <= 512 * 1024 else { throw LocalToolError.tooLarge }
        let data = try Data(contentsOf: url)
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { throw LocalToolError.notText }
        return text
    }

    public func importText(_ text: String, name: String, agentID: UUID) throws {
        try writeText(text, path: name, agentID: agentID, expected: nil)
    }

    public func deleteFile(_ file: LocalAgentFile, agentID: UUID) throws {
        let url = try fileURL(file.path, agentID: agentID)
        guard !file.directory, url == file.url, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw LocalToolError.invalid
        }
        try FileManager.default.removeItem(at: url)
    }

    private func writeText(_ text: String, path: String, agentID: UUID, expected: String?) throws {
        guard text.utf8.count <= 512 * 1024, !text.utf8.contains(0) else { throw LocalToolError.tooLarge }
        let url = try fileURL(path, agentID: agentID)
        let manager = FileManager.default
        if let expected {
            guard try fileText(path, agentID: agentID) == expected else { throw LocalToolError.changed }
        } else if manager.fileExists(atPath: url.path) { throw LocalToolError.changed }
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    func handleFile(_ call: LocalDeviceCall, agentID: UUID, environment: LocalToolEnvironment) async throws -> LocalValue {
        switch call.name {
        case "files.list":
            let files = try files(for: agentID, path: call.arguments["path"]?.asString ?? ".")
            return .array(files.prefix(200).map { file in
                .object(["path": .string(file.path), "directory": .bool(file.directory), "bytes": .number(Double(file.size))])
            })
        case "files.read":
            let text = try fileText(call.string("path"), agentID: agentID)
            let offset = try call.integer("offset", default: 0)
            guard offset >= 0, offset <= text.count else { throw LocalToolError.invalid }
            let part = text.dropFirst(offset).prefix(16_000)
            return .object(["text": .string(String(part)), "total": .number(Double(text.count)),
                            "next": offset + part.count < text.count ? .number(Double(offset + part.count)) : .null])
        case "files.grep":
            let query = try call.string("query")
            var matches: [LocalValue] = []
            var paths = ["."]
            var budget = 300
            while let path = paths.popLast(), budget > 0, matches.count < 40 {
                for file in try files(for: agentID, path: path) {
                    try Task.checkCancellation()
                    budget -= 1
                    if budget < 0 { break }
                    if file.directory { paths.append(file.path); continue }
                    guard let text = try? fileText(file.path, agentID: agentID) else { continue }
                    for (line, content) in text.components(separatedBy: .newlines).enumerated()
                    where content.localizedCaseInsensitiveContains(query) {
                        matches.append(.object(["path": .string(file.path), "line": .number(Double(line + 1)),
                                                "text": .string(String(content.prefix(260)))]))
                        if matches.count == 40 { return .array(matches) }
                    }
                }
            }
            return .array(matches)
        case "files.write", "files.edit":
            let path = try call.string("path")
            let url = try fileURL(path, agentID: agentID)
            let prior = FileManager.default.fileExists(atPath: url.path) ? try fileText(path, agentID: agentID) : nil
            let text: String
            let review: String
            if call.name == "files.edit" {
                let old = try call.string("old_text")
                guard let prior, let new = call.arguments["new_text"]?.asString,
                      let range = prior.range(of: old, options: .literal),
                      prior[range.upperBound...].range(of: old, options: .literal) == nil else { throw LocalToolError.invalid }
                text = prior.replacingCharacters(in: range, with: new)
                review = "Replace\n\(old)\n\nWith\n\(new)"
            } else {
                guard let content = call.arguments["content"]?.asString else { throw LocalToolError.invalid }
                text = content
                review = content
            }
            try await environment.confirm(LocalApproval(prior == nil ? "Create file?" : "Change file?",
                                                        path + "\n\n" + review, action: "Save"))
            try writeText(text, path: path, agentID: agentID, expected: prior)
            return .object(["path": .string(path), "bytes": .number(Double(text.utf8.count))])
        default: throw LocalToolError.unavailable
        }
    }
}
