import Foundation
import Logging
import Protocols

/// The Core instance is the only writer. Task mutations and fired reminders share one atomic commit.
actor PersonalPlanner {
    enum Failure: String, Error {
        case invalidItem = "invalid_item"
        case notFound = "not_found"
        case conflict
        case capacity
    }

    private struct Entry: Codable {
        var item: PlannerItem
        var reminder: PlannerReminder?
        // Unlike the visible reminder, this remains after finishing and reopening the same slot.
        var fired = false
    }

    private typealias State = [String: [Entry]]
    private var state: State?
    private let directory: URL
    private let file: URL
    private let now: @Sendable () -> Date
    private let logger = Logger.sloppy(label: "sloppy.planner")
    private var runner: Task<Void, Never>?

    init(directory: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.file = directory.appendingPathComponent("planner-v1.json")
        self.now = now
    }

    func start() {
        guard runner == nil else { return }
        tick()
        runner = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                await self?.tick()
            }
        }
    }

    func stop() {
        runner?.cancel()
        runner = nil
    }

    private func tick() {
        guard !Task.isCancelled else { return }
        do { try reconcile() }
        catch { logger.warning("Could not reconcile planner reminders", metadata: ["errorType": "\(type(of: error))"]) }
    }

    func reconcile() throws {
        var next = try load()
        let instant = now()
        var changed = false
        for owner in Array(next.keys) {
            for i in next[owner, default: []].indices {
                let entry = next[owner, default: []][i]
                guard !entry.item.completed, !entry.fired, let end = entry.item.slot?.end, end <= instant else { continue }
                next[owner, default: []][i].fired = true
                next[owner, default: []][i].reminder = .init(
                    id: UUID(), itemId: entry.item.id, title: entry.item.title, dueAt: end
                )
                changed = true
            }
        }
        if changed { try save(next) }
    }

    func snapshot(owner: String) throws -> PlannerSnapshot {
        let entries = try load()[owner] ?? []
        return .init(items: entries.map(\.item), reminders: entries.compactMap(\.reminder).sorted { $0.dueAt > $1.dueAt })
    }

    func create(_ draft: PlannerDraft, owner: String) throws -> PlannerItem {
        let title = try Self.title(draft.title)
        try Self.validate(draft.slot)
        var next = try load()
        guard next[owner, default: []].count < 2_000 else { throw Failure.capacity }
        let item = PlannerItem(id: UUID(), title: title, slot: draft.slot, completed: false, revision: 1)
        next[owner, default: []].append(.init(item: item))
        try save(next)
        return item
    }

    func edit(_ edit: PlannerEdit, id: UUID, owner: String) throws -> PlannerItem {
        let title = try Self.title(edit.draft.title)
        try Self.validate(edit.draft.slot)
        return try mutate(id: id, owner: owner, revision: edit.revision) { entry in
            entry.item.title = title
            Self.changeSlot(edit.draft.slot, in: &entry)
        }
    }

    func reschedule(_ request: PlannerReschedule, id: UUID, owner: String) throws -> PlannerItem {
        try Self.validate(request.slot)
        return try mutate(id: id, owner: owner, revision: request.revision) { entry in
            Self.changeSlot(request.slot, in: &entry)
        }
    }

    func complete(_ request: PlannerCompletion, id: UUID, owner: String) throws -> PlannerItem {
        try mutate(id: id, owner: owner, revision: request.revision) { entry in
            entry.item.completed = request.completed
            if request.completed { entry.reminder = nil }
        }
    }

    private static func changeSlot(_ slot: PlannerSlot?, in entry: inout Entry) {
        // A zone-label change alone does not reset a delivered reminder.
        if slot?.start != entry.item.slot?.start || slot?.end != entry.item.slot?.end {
            entry.reminder = nil
            entry.fired = false
        }
        entry.item.slot = slot
    }

    private func mutate(id: UUID, owner: String, revision: Int, update: (inout Entry) -> Void) throws -> PlannerItem {
        var next = try load()
        guard var entries = next[owner], let index = entries.firstIndex(where: { $0.item.id == id }) else {
            throw Failure.notFound
        }
        guard entries[index].item.revision == revision else { throw Failure.conflict }
        update(&entries[index])
        entries[index].item.revision += 1
        next[owner] = entries
        try save(next)
        return entries[index].item
    }

    private static func title(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 512,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw Failure.invalidItem }
        return value
    }

    private static func validate(_ slot: PlannerSlot?) throws {
        guard let slot else { return }
        guard slot.timeZone.utf8.count <= 64, TimeZone(identifier: slot.timeZone) != nil,
              slot.end > slot.start, slot.end.timeIntervalSince(slot.start) <= 48 * 3_600 else {
            throw Failure.invalidItem
        }
    }

    private func load() throws -> State {
        if let state { return state }
        let loaded: State
        do { loaded = try JSONDecoder().decode(State.self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { loaded = [:] }
        state = loaded
        return loaded
    }

    private func save(_ next: State) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        state = next
    }
}
