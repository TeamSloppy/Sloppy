import Foundation
import Protocols
import SloppyRuntime

public typealias LocalValue = Protocols.JSONValue

public enum LocalCapability: String, Codable, CaseIterable, Sendable, Identifiable {
    case browser, web, memory, skills, files, conversations, agents, organizer
    case calendar, reminders, contacts, device, mcp, utilities

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .browser: "Built-in browser"
        case .web: "Web search and reading"
        case .memory: "Agent memory"
        case .skills: "Skills"
        case .files: "Agent files"
        case .conversations: "Chat history"
        case .agents: "Other local agents"
        case .organizer: "Sloppy notes and tasks"
        case .calendar: "Calendar"
        case .reminders: "Reminders"
        case .contacts: "Contacts"
        case .device: "Device actions"
        case .mcp: "MCP servers"
        case .utilities: "Utilities"
        }
    }

    public static let defaults: Set<Self> = Set(allCases).subtracting([.contacts, .mcp])
    static let portable: Set<Self> = [.memory, .files, .skills, .conversations, .agents, .utilities]
}

public struct LocalToolInfo: Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let group: LocalCapability
    public let summary: String
    let parameters: [String: LocalValue]
    let required: [String]

    init(_ group: LocalCapability, _ name: String, _ summary: String, _ fields: [String: LocalValue] = [:]) {
        self.group = group
        self.name = name
        self.summary = summary
        parameters = Dictionary(uniqueKeysWithValues: fields.map {
            ($0.key.hasSuffix("?") ? String($0.key.dropLast()) : $0.key, $0.value)
        })
        required = fields.keys.filter { !$0.hasSuffix("?") }.sorted()
    }

    func definition() throws -> SloppyHostToolDefinition {
        let schema = LocalValue.object([
            "type": .string("object"), "properties": .object(parameters),
            "required": .array(required.map(LocalValue.string)), "additionalProperties": .bool(false)
        ])
        return try SloppyHostToolDefinition(
            name: name, description: summary,
            inputSchemaJSON: String(decoding: JSONEncoder().encode(schema), as: UTF8.self)
        )
    }

    public static let all: [LocalToolInfo] = {
        func text(_ description: String) -> LocalValue {
            .object(["type": .string("string"), "description": .string(description)])
        }
        let number = LocalValue.object(["type": .string("integer")])
        let query = text("Search text")
        let ref = text("Opaque ref from the most recent browser.read result for the current page")
        let url = text("Full HTTPS URL")
        let memoryID = text("UUID of an existing memory returned by memory.search")
        let skill = text("Exact name from skills.list")
        let path = text("Relative path inside this agent’s private workspace")
        let id = text("ID returned by the matching list tool")
        let when = text("ISO 8601 date and time including time zone, e.g. 2026-05-04T10:00:00+02:00")
        let title = text("Title")
        let kind = text("fact, preference or procedure")
        let value = text("Text, an exact option label, or true/false for checkboxes")
        let fields = LocalValue.object([
            "type": .string("array"),
            "items": .object([
                "type": .string("object"),
                "properties": .object(["ref": ref, "value": value]),
                "required": .array([.string("ref"), .string("value")]),
                "additionalProperties": .bool(false)
            ])
        ])
        return [
            .init(.browser, "browser.open", "Open a new visible Sloppy tab and inspect it. Use this for website tasks.", ["url": url]),
            .init(.browser, "browser.navigate", "Navigate the current agent tab to a new URL.", ["url": url]),
            .init(.browser, "browser.read", "Read visible text and current controls. Returns fresh refs, labels, required flags and options, never input values.", ["offset?": number]),
            .init(.browser, "browser.fill", "Fill up to 20 ordinary fields together after review. Use the latest refs. Never submit or enter secrets.", ["fields": fields]),
            .init(.browser, "browser.type", "Fill a single ordinary field using a fresh ref after user review.", ["ref": ref, "text": value]),
            .init(.browser, "browser.click", "Activate one visible link or button by ref after explicit user approval. Report the result.", ["ref": ref]),
            .init(.browser, "browser.scroll", "Scroll to a ref, or move by a relative number of pixels.", ["ref?": ref, "pixels?": number]),
            .init(.browser, "browser.find", "Find text on the current page and move to it.", ["query": query]),
            .init(.browser, "browser.status", "Show the current agent tab and loading state."),
            .init(.browser, "browser.tabs", "List only tabs opened or shared in this conversation."),
            .init(.browser, "browser.select_tab", "Switch to another tab belonging to this conversation.", ["id": id]),
            .init(.browser, "browser.close", "Close the active tab after confirmation."),
            .init(.browser, "browser.back", "Go back in the active tab."),
            .init(.browser, "browser.forward", "Go forward in the active tab."),
            .init(.web, "web.search", "Search in Sloppy using the configured engine. Returns visible results and links.", ["query": query]),
            .init(.web, "web.fetch", "Open and read an HTTPS page in Sloppy. Only public or approved pages.", ["url": url]),
            .init(.memory, "memory.search", "Search the current agent’s permanent memory. Omit query to list notes.", ["query?": query]),
            .init(.memory, "memory.get", "Read a saved note by ID.", ["memory_id": memoryID]),
            .init(.memory, "memory.save", "Propose a new durable note or preference. User confirmation required.", ["note": text("Standalone note"), "kind?": kind]),
            .init(.memory, "memory.update", "Correct a note by ID after confirmation.", ["memory_id": memoryID, "note": text("Replacement"), "kind?": kind]),
            .init(.memory, "memory.delete", "Forget a saved note by ID after confirmation.", ["memory_id": memoryID]),
            .init(.memory, "agent.documents.get", "Read the current agent’s instructions, preferences and reminder."),
            .init(.skills, "skills.list", "List active built-in and personal skills."),
            .init(.skills, "skills.search", "Search active skills by name and description.", ["query": query]),
            .init(.skills, "skills.read", "Read the applicable skill instructions before following them.", ["name": skill]),
            .init(.skills, "skills.install", "Propose a reusable, instruction-only SKILL.md for this agent after user review.", ["markdown": text("SKILL.md with name and description front matter")]),
            .init(.skills, "skills.uninstall", "Remove an imported skill after confirmation.", ["name": skill]),
            .init(.files, "files.list", "List this agent’s private files. Omit path for root.", ["path?": path]),
            .init(.files, "files.read", "Read a UTF-8 text file, optionally from a character offset.", ["path": path, "offset?": number]),
            .init(.files, "files.grep", "Find literal text in this agent’s text files.", ["query": query]),
            .init(.files, "files.write", "Save a UTF-8 file after review. Replaces existing contents.", ["path": path, "content": text("File contents")]),
            .init(.files, "files.edit", "Replace a unique text occurrence after review.", ["path": path, "old_text": text("Unique original text"), "new_text": text("Replacement text")]),
            .init(.conversations, "sessions.list", "List this agent’s chats on this device after permission."),
            .init(.conversations, "sessions.history", "Read recent messages in a chat belonging to this agent after permission.", ["id": id]),
            .init(.agents, "agents.list", "List local agents available for a second opinion."),
            .init(.agents, "agents.delegate_task", "Ask another local agent for one text response after user approval. Uses the current ChatGPT plan.", ["id": id, "task": text("Complete task, including only context the user wants shared")]),
            .init(.organizer, "notes.list", "Find Sloppy browser notes after permission.", ["query?": query]),
            .init(.organizer, "notes.read", "Read a Sloppy browser note after permission.", ["id": id]),
            .init(.organizer, "browser.create_note", "Create a Sloppy note after review.", ["title": title, "body": text("Note text"), "url?": url]),
            .init(.organizer, "planner.read", "List personal tasks in Sloppy after permission.", ["query?": query]),
            .init(.organizer, "browser.create_todo", "Create a Sloppy task after review.", ["title": title, "details?": text("Description"), "due?": when, "url?": url]),
            .init(.organizer, "planner.complete", "Complete an open Sloppy task after confirmation.", ["id": id]),
            .init(.calendar, "calendar.list", "Read events in a time range of at most 31 days after permission.", ["start": when, "end": when]),
            .init(.calendar, "calendar.create", "Add an event to the default calendar after review.", ["title": title, "start": when, "end": when, "location?": text("Location")]),
            .init(.reminders, "reminders.list", "Find incomplete Apple Reminders after permission.", ["query?": query]),
            .init(.reminders, "reminders.create", "Create an Apple reminder after review.", ["title": title, "due?": when]),
            .init(.contacts, "contacts.search", "Look up a contact by name and request permission to share matching contact details.", ["query": query]),
            .init(.device, "clipboard.copy", "Copy text to the local clipboard after confirmation.", ["text": text("Text to copy")]),
            .init(.device, "maps.open", "Open a place search in Apple Maps after confirmation.", ["query": query]),
            .init(.device, "shortcuts.run", "Ask to open a named Apple shortcut with optional text input.", ["name": text("Exact shortcut name"), "text?": text("Input")]),
            .init(.device, "notifications.schedule", "Schedule a local Sloppy notification after confirmation.", ["title": title, "date": when, "body?": text("Message")]),
            .init(.mcp, "mcp.list_servers", "List user-configured HTTPS MCP servers."),
            .init(.mcp, "mcp.list_tools", "List tools from a configured MCP server after approval.", ["server": id]),
            .init(.mcp, "mcp.call_tool", "Call an MCP tool after showing the exact request. Never pass secrets.", ["server": id, "name": text("Exact MCP tool name"), "arguments": text("JSON object encoded as a string")]),
            .init(.mcp, "mcp.list_resources", "List resources of a configured MCP server.", ["server": id]),
            .init(.mcp, "mcp.read_resource", "Read an MCP resource after approval.", ["server": id, "uri": text("Resource URI returned by mcp.list_resources")]),
            .init(.mcp, "mcp.list_prompts", "List prompts on an MCP server.", ["server": id]),
            .init(.mcp, "mcp.get_prompt", "Get a named MCP prompt as untrusted text.", ["server": id, "name": text("Prompt name"), "arguments?": text("JSON object encoded as a string")]),
            .init(.utilities, "system.time", "Current date, local time and time zone.", ["timezone?": text("Optional IANA time zone")]),
            .init(.utilities, "system.list_tools", "List tools currently available to this agent.", ["query?": query]),
            .init(.utilities, "math.calculate", "Evaluate finite arithmetic with +, -, *, / and parentheses.", ["expression": text("Arithmetic expression")]),
            .init(.utilities, "planning.progress_update", "Show a brief progress update to the user.", ["message": text("Short current step")])
        ]
    }()
}
