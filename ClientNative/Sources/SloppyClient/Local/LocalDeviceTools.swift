#if os(iOS)
import Foundation
@preconcurrency import Contacts
@preconcurrency import EventKit
import UIKit
import UserNotifications
import SloppyLocalAgent

@MainActor
enum LocalDeviceTools {
    static func run(
        _ call: LocalDeviceCall, approve: LocalToolEnvironment.Approval
    ) async throws -> LocalValue {
        func confirm(_ title: String, _ detail: String, action: String = "Allow once") async throws {
            try Task.checkCancellation()
            guard await approve(.init(title, detail, action: action)) else { throw LocalToolError.denied }
            try Task.checkCancellation()
        }
        let query = call.arguments["query"]?.asString ?? ""
        let store = BrowserOrganizerStore.shared
        switch call.name {
        case "notes.list":
            try await confirm("Share Sloppy note titles with ChatGPT?", query.isEmpty ? "Up to 30 local notes." : query)
            return .array(store.filteredNotes(query: query).prefix(30).map { note in
                .object(["id": .string(note.id.uuidString), "title": .string(note.displayTitle)])
            })
        case "notes.read":
            let id = try call.id()
            guard let note = store.note(id) else { throw LocalToolError.missing }
            try await confirm("Share this note with ChatGPT?", String(note.markdown.prefix(16_000)))
            return .string(String(note.markdown.prefix(16_000)))
        case "browser.create_note":
            let title = try call.string("title")
            let body = try call.string("body")
            let url = call.arguments["url"]?.asString == nil ? nil : try call.url()
            try await confirm("Save a Sloppy note?", "\(title)\n\n\(body)\n\(url?.absoluteString ?? "")", action: "Save")
            let id = store.createNote(pageURL: url)
            store.updateNote(id) { $0.title = title; $0.body = body }
            return .string(id.uuidString)
        case "planner.read":
            try await confirm("Share Sloppy tasks with ChatGPT?", query.isEmpty ? "Up to 30 open tasks." : query)
            return .array(store.filteredTasks(query: query, filter: .all, now: Date()).filter { !$0.isCompleted }.prefix(30).map {
                .object(["id": .string($0.id.uuidString), "title": .string($0.title),
                         "details": .string(String($0.details.prefix(400))), "due": isoDate($0.dueAt)])
            })
        case "browser.create_todo":
            let title = try call.string("title")
            let details = call.arguments["details"]?.asString ?? ""
            let due = call.arguments["due"]?.asString == nil ? nil : try call.date("due")
            let url = call.arguments["url"]?.asString == nil ? nil : try call.url()
            try await confirm("Create Sloppy task?", [title, details, due?.formatted(), url?.absoluteString]
                .compactMap { $0 }.joined(separator: "\n"), action: "Create")
            let item = BrowserPersonalTask(title: title, details: details, dueAt: due, pageURL: url)
            guard store.saveTask(item) else { throw LocalToolError.operationFailed }
            return .string(item.id.uuidString)
        case "planner.complete":
            let id = try call.id()
            guard let task = store.tasks.first(where: { $0.id == id && !$0.isCompleted }) else { throw LocalToolError.missing }
            try await confirm("Complete task?", task.title, action: "Complete")
            guard store.tasks.contains(task) else { throw LocalToolError.changed }
            store.toggleTask(id)
            return .bool(true)
        case "calendar.list", "calendar.create":
            let start = try call.date("start")
            let end = try call.date("end")
            guard end > start, end.timeIntervalSince(start) <= 31 * 86400 else { throw LocalToolError.invalid }
            let dates = "\(start.formatted()) – \(end.formatted())"
            let calendar = EKEventStore()
            if call.name == "calendar.list" {
                try await confirm("Share calendar events with ChatGPT?", dates + "\nEvent titles, times and locations.")
                guard try await calendar.requestFullAccessToEvents() else { throw LocalToolError.denied }
                try Task.checkCancellation()
                let predicate = calendar.predicateForEvents(withStart: start, end: end, calendars: nil)
                return .array(calendar.events(matching: predicate).prefix(60).map {
                    .object(["title": .string($0.title ?? ""), "location": .string($0.location ?? ""),
                             "start": isoDate($0.startDate), "end": isoDate($0.endDate)])
                })
            }
            let title = try call.string("title")
            let location = call.arguments["location"]?.asString
            try await confirm("Add to your default calendar?", "\(title)\n\(dates)\n\(location ?? "")", action: "Add")
            guard try await calendar.requestWriteOnlyAccessToEvents() else { throw LocalToolError.denied }
            try Task.checkCancellation()
            guard let target = calendar.defaultCalendarForNewEvents else { throw LocalToolError.unavailable }
            let event = EKEvent(eventStore: calendar)
            event.calendar = target
            event.title = title
            event.startDate = start
            event.endDate = end
            event.location = location
            try calendar.save(event, span: .thisEvent)
            return .bool(true)
        case "reminders.create", "reminders.list":
            let reminders = EKEventStore()
            if call.name == "reminders.list" {
                try await confirm("Share reminder titles and dates with ChatGPT?", query.isEmpty ? "Up to 40 open reminders." : query)
                guard try await reminders.requestFullAccessToReminders() else { throw LocalToolError.denied }
                try Task.checkCancellation()
                return await withCheckedContinuation { continuation in
                    let predicate = reminders.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
                    reminders.fetchReminders(matching: predicate) { matches in
                        var rows: [LocalValue] = []
                        for item in matches ?? [] where query.isEmpty || (item.title ?? "").localizedCaseInsensitiveContains(query) {
                            rows.append(.object(["title": .string(item.title ?? ""),
                                                 "due": isoDate(item.dueDateComponents?.date)]))
                            if rows.count >= 40 { break }
                        }
                        continuation.resume(returning: .array(rows))
                    }
                }
            }
            let title = try call.string("title")
            let due = call.arguments["due"]?.asString == nil ? nil : try call.date("due")
            try await confirm("Add to Apple Reminders?", title + "\n" + (due?.formatted() ?? "No date"), action: "Add")
            guard try await reminders.requestFullAccessToReminders() else { throw LocalToolError.denied }
            try Task.checkCancellation()
            guard let target = reminders.defaultCalendarForNewReminders() else { throw LocalToolError.unavailable }
            let reminder = EKReminder(eventStore: reminders)
            reminder.title = title
            reminder.calendar = target
            if let due {
                reminder.dueDateComponents = Calendar.current.dateComponents(
                    [.calendar, .timeZone, .year, .month, .day, .hour, .minute], from: due
                )
                reminder.addAlarm(EKAlarm(absoluteDate: due))
            }
            try reminders.save(reminder, commit: true)
            return .bool(true)
        case "contacts.search":
            let name = try call.string("query")
            guard name.count > 1 else { throw LocalToolError.invalid }
            try await confirm("Find contacts on this device?", "Search for \(name). You can review the results before sharing.")
            let contacts = CNContactStore()
            guard try await contacts.requestAccess(for: .contacts) else { throw LocalToolError.denied }
            try Task.checkCancellation()
            let matches = try contacts.unifiedContacts(
                matching: CNContact.predicateForContacts(matchingName: name),
                keysToFetch: [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactPhoneNumbersKey,
                              CNContactEmailAddressesKey] as [CNKeyDescriptor]
            )
            let rows = matches.prefix(3).map { contact in
                ([contact.givenName + " " + contact.familyName] + contact.phoneNumbers.prefix(2).map { $0.value.stringValue }
                    + contact.emailAddresses.prefix(2).map { String($0.value) }).joined(separator: "\n")
            }
            if !rows.isEmpty { try await confirm("Share with ChatGPT?", rows.joined(separator: "\n\n"), action: "Share") }
            return .array(rows.map(LocalValue.string))
        case "clipboard.copy":
            let text = try call.string("text")
            try await confirm("Replace clipboard contents?", text, action: "Copy")
            UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: [.localOnly: true])
            return .bool(true)
        case "shortcuts.run", "maps.open":
            let shortcut = call.name == "shortcuts.run"
            let name = try call.string(shortcut ? "name" : "query")
            let text = call.arguments["text"]?.asString
            var parts = URLComponents(string: shortcut ? "shortcuts://run-shortcut" : "https://maps.apple.com/")
            var parameters = [URLQueryItem(name: shortcut ? "name" : "q", value: name)]
            if shortcut, let text {
                parameters += [.init(name: "input", value: "text"), .init(name: "text", value: text)]
            }
            parts?.queryItems = parameters
            guard let url = parts?.url else { throw LocalToolError.invalidURL }
            try await confirm(shortcut ? "Run this shortcut?" : "Open in Maps?",
                              name + (text.map { "\n\nInput\n" + $0 } ?? "") +
                              (shortcut ? "\n\nOnly run shortcuts you trust. Their actions may change data." : ""),
                              action: shortcut ? "Run" : "Open")
            guard await UIApplication.shared.open(url) else { throw LocalToolError.unavailable }
            return .string("Opened the app. Further actions and completion are not verified.")
        case "notifications.schedule":
            let date = try call.date("date")
            let title = try call.string("title")
            let body = call.arguments["body"]?.asString ?? ""
            guard date.timeIntervalSinceNow > 0 else { throw LocalToolError.invalid }
            try await confirm("Schedule notification?", "\(date.formatted())\n\(title)\n\(body)", action: "Schedule")
            let center = UNUserNotificationCenter.current()
            guard try await center.requestAuthorization(options: [.alert, .sound]) else { throw LocalToolError.denied }
            try Task.checkCancellation()
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second, .timeZone], from: date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: trigger))
            return .bool(true)
        default:
            throw LocalToolError.unavailable
        }
    }

    private nonisolated static func isoDate(_ date: Date?) -> LocalValue {
        date.map { .string(ISO8601DateFormatter().string(from: $0)) } ?? .null
    }
}
#endif
