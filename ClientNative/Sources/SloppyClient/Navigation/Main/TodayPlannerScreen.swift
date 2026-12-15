import Foundation
import SloppyClientCore
import SloppyClientUI
import SwiftUI

@MainActor
struct TodayPlannerScreen: View {
    let apiClient: SloppyAPIClient
    @Environment(\.scenePhase) private var scenePhase
    @State private var date = Date.now
    @State private var snapshot: PersonalPlannerSnapshot?
    @State private var title = ""
    @State private var failure: String?
    @State private var writing = false
    @State private var editing: PersonalPlannerItem?

    private var calendar: Calendar { .autoupdatingCurrent }
    private var items: [PersonalPlannerItem] { snapshot?.items ?? [] }
    private var scheduled: [PersonalPlannerItem] {
        guard let day = calendar.dateInterval(of: .day, for: date) else { return [] }
        return items.compactMap { item -> (PersonalPlannerItem, Date)? in
            guard let slot = item.slot, slot.start < day.end, slot.end > day.start else { return nil }
            return (item, slot.start)
        }.sorted { $0.1 < $1.1 }.map(\.0)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Today").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    DatePicker("Planner date", selection: $date, displayedComponents: .date)
                        .fixedSize()
                    Text(TimeZone.autoupdatingCurrent.identifier).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    TextField("New task", text: $title)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("planner.quick-add")
                        .onSubmit(add)
                    Button("Add", action: add)
                        .buttonStyle(.borderedProminent)
                        .disabled(writing || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let failure {
                    VStack(alignment: .leading) {
                        Text(failure).foregroundStyle(.secondary)
                        Button("Retry") { Task { await reload() } }
                    }
                }
                if snapshot == nil, failure == nil { ProgressView("Loading planner…") }
                if let snapshot {
                    if !snapshot.reminders.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Reminders").font(.headline).accessibilityAddTraits(.isHeader)
                            ForEach(snapshot.reminders) { reminder in
                                Label("Slot ended: \(reminder.title)", systemImage: "bell")
                            }
                        }
                    }
                    section("Schedule", items: scheduled, empty: "No time blocks for this day.")
                    section("Inbox", items: items.filter { $0.slot == nil && !$0.completed }, empty: "No unscheduled tasks.")
                    let completed = items.filter { $0.slot == nil && $0.completed }
                    if !completed.isEmpty { section("Completed inbox tasks", items: completed, empty: "") }
                }
            }
            .frame(maxWidth: 700, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("planner.today")
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                if !writing { await reload(reportFailure: snapshot == nil) }
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
        .sheet(item: $editing) { item in
            TodayPlannerEditor(item: item, day: date) { newTitle, slot in
                _ = try await apiClient.editPlannerItem(item, title: newTitle, slot: slot)
                if let slot { date = slot.start }
                await reload()
            }
        }
    }

    private func section(_ heading: String, items: [PersonalPlannerItem], empty: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(heading).font(.headline).accessibilityAddTraits(.isHeader)
            if items.isEmpty { Text(empty).foregroundStyle(.secondary).padding(.vertical, 8) }
            ForEach(items) { item in
                HStack(alignment: .center, spacing: 12) {
                    Button {
                        mutate { _ = try await apiClient.setPlannerItemCompleted(item, completed: !item.completed) }
                    } label: {
                        Image(systemName: item.completed ? "checkmark.circle.fill" : "circle")
                            .frame(minWidth: 32, minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(item.completed ? "Reopen \(item.title)" : "Complete \(item.title)")
                    Button { editing = item } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            if let slot = item.slot {
                                Text("\(slot.start.formatted(date: .omitted, time: .shortened)) – \(slot.end.formatted(date: .omitted, time: .shortened))")
                                    .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            Text(item.title).strikethrough(item.completed)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Edit title and time block")
                    .contextMenu { ShareLink(item: item.reference) { Label("Share task reference", systemImage: "square.and.arrow.up") } }
                }
                .disabled(writing)
                Divider()
            }
        }
    }

    private func add() {
        let draft = title
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        mutate {
            _ = try await apiClient.createPlannerItem(title: draft)
            if title == draft { title = "" }
        }
    }

    private func mutate(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !writing else { return }
        writing = true
        Task {
            defer { writing = false }
            do { try await operation(); await reload() }
            catch {
                await reload()
                failure = "Could not save your task. Check the latest list and try again."
            }
        }
    }

    private func reload(reportFailure: Bool = true) async {
        do {
            let next = try await apiClient.fetchPersonalPlanner()
            guard !Task.isCancelled else { return }
            snapshot = next
            if reportFailure { failure = nil }
        } catch {
            guard !Task.isCancelled, reportFailure else { return }
            failure = "Could not load the planner from this Core."
        }
    }
}

@MainActor
private struct TodayPlannerEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var scheduled: Bool
    @State private var start: Date
    @State private var end: Date
    @State private var saving = false
    @State private var failed = false
    private let timeZone: TimeZone
    let save: @MainActor (String, PersonalPlannerSlot?) async throws -> Void

    init(item: PersonalPlannerItem, day: Date, save: @escaping @MainActor (String, PersonalPlannerSlot?) async throws -> Void) {
        let zone = item.slot.flatMap { TimeZone(identifier: $0.timeZone) } ?? .current
        var calendar = Calendar.autoupdatingCurrent
        calendar.timeZone = zone
        let start = item.slot?.start ?? calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
        _title = State(initialValue: item.title)
        _scheduled = State(initialValue: item.slot != nil)
        _start = State(initialValue: start)
        _end = State(initialValue: item.slot?.end ?? start.addingTimeInterval(3600))
        self.timeZone = zone
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Edit task").font(.title2.bold())
            TextField("Task title", text: $title).textFieldStyle(.roundedBorder)
            Toggle("Schedule a time block", isOn: $scheduled)
            if scheduled {
                DatePicker("Starts", selection: $start)
                DatePicker("Ends", selection: $end)
                Text(timeZone.identifier).font(.caption).foregroundStyle(.secondary)
                if end <= start { Text("End must be after start.").font(.caption).foregroundStyle(.secondary) }
            }
            if failed { Text("Could not save. Reopen this task to load its latest revision.").foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button("Save") {
                    saving = true
                    Task {
                        do {
                            try await save(title, scheduled ? .init(start: start, end: end, timeZone: timeZone.identifier) : nil)
                            dismiss()
                        } catch { failed = true; saving = false }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(saving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (scheduled && end <= start))
            }
        }
        .padding(24)
        .environment(\.timeZone, timeZone)
        .interactiveDismissDisabled(saving)
#if os(macOS)
        .frame(minWidth: 380)
#endif
    }
}
