import Foundation
import Testing
@testable import SloppyLive

@MainActor
struct FormSessionTests {
    @Test func onePlanFillsEightFields() throws {
        let form = SampleForm()
        var session = FormSession(surface: form)
        let observation = try session.observe()
        let edits = observation.emptyFields.map { Edit(field: $0, text: "東京–🙂") }
        try session.apply(FormPlan(edits: edits), observed: observation)
        #expect(session.verified == 8)
        #expect(try session.observe().emptyFields.isEmpty)
        #expect(form.values.count == 8)
    }

    @Test func valuesStayLocalAndStalePlanFailsBeforeMutation() throws {
        let form = SampleForm()
        var session = FormSession(surface: form)
        let observation = try session.observe()
        try form.write(Edit(field: "City", text: "private"))
        let data = try JSONEncoder().encode(session.observe())
        let visible = String(decoding: data, as: UTF8.self)
        #expect(!visible.contains("City") && !visible.contains("private"))
        let plan = FormPlan(edits: [.init(field: "Owner", text: "A"), .init(field: "City", text: "B")])
        #expect(throws: (any Error).self) { try session.apply(plan, observed: observation) }
        #expect(form.values == ["City": "private"])
    }

    @Test func invalidPlansNeverRunAPrefix() throws {
        let form = SampleForm()
        var session = FormSession(surface: form)
        let observation = try session.observe()
        for bad in [Edit(field: "Owner", text: "duplicate"), Edit(field: "Unknown", text: "B"),
                    Edit(field: "City", text: "a\nb"), Edit(field: "City", text: String(repeating: "x", count: 1025))] {
            let plan = FormPlan(edits: [.init(field: "Owner", text: "A"), bad])
            #expect(throws: (any Error).self) { try session.apply(plan, observed: observation) }
        }
        #expect(form.values.isEmpty)
    }

    @Test func rejectedWriteStopsBeforeNextField() throws {
        final class RejectingForm: FormSurface {
            let fields = ["A", "B"]
            var attempts = 0
            func read(_ field: String) throws -> String { "" }
            func write(_ edit: Edit) throws { attempts += 1 }
        }
        let form = RejectingForm()
        var session = FormSession(surface: form)
        let observation = try session.observe()
        let plan = FormPlan(edits: form.fields.map { Edit(field: $0, text: "text") })
        #expect(throws: (any Error).self) { try session.apply(plan, observed: observation) }
        #expect(form.attempts == 1 && session.verified == 0)
    }

    @Test func autofillBetweenStepsNeverGetsOverwritten() throws {
        final class AutofillForm: FormSurface {
            let fields = ["City", "Country"]
            var values: [String: String] = [:]
            func read(_ field: String) throws -> String { values[field] ?? "" }
            func write(_ edit: Edit) throws {
                if edit.field == "City" { values["Country"] = "Automatic" }
                values[edit.field] = edit.text
            }
        }
        let form = AutofillForm()
        var session = FormSession(surface: form)
        let observation = try session.observe()
        let plan = FormPlan(edits: [.init(field: "City", text: "Osaka"), .init(field: "Country", text: "Japan")])
        #expect(throws: (any Error).self) { try session.apply(plan, observed: observation) }
        #expect(session.verified == 1)
        #expect(form.values["Country"] == "Automatic")
    }

    @Test func cancellationCannotStartAnEdit() async throws {
        let task = Task {
            let form = SampleForm()
            var session = FormSession(surface: form)
            let observation = try session.observe()
            let plan = FormPlan(edits: [.init(field: "Owner", text: "A")])
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(throws: CancellationError.self) { try session.apply(plan, observed: observation) }
            #expect(form.values.isEmpty)
        }
        try await task.value
    }
}
