import Foundation
import SloppyComputerControl

struct Edit: Codable, Equatable {
    let field: String
    let text: String
}

struct FormPlan: Codable {
    let edits: [Edit]
}

/// A session owns references to the original controls. Only labels leave the process.
@MainActor
protocol FormSurface {
    var fields: [String] { get }
    func read(_ field: String) throws -> String
    func write(_ edit: Edit) throws
}

@MainActor
struct FormSession {
    let surface: any FormSurface
    private(set) var verified = 0

    struct Observation: Encodable {
        let emptyFields: [String]
    }

    func observe() throws -> Observation {
        let fields = surface.fields
        guard !fields.isEmpty, fields.count <= 64, Set(fields).count == fields.count else {
            throw ComputerControlError.invalidArguments("Expected 1–64 uniquely named fields.")
        }
        let empty = try fields.filter { try surface.read($0).isEmpty }
        return Observation(emptyFields: empty)
    }

    mutating func apply(_ plan: FormPlan, observed: Observation) throws {
        try preflight(plan, observed: observed)
        for edit in plan.edits { try perform(edit) }
        try verifyAll(plan)
    }

    func preflight(_ plan: FormPlan, observed: Observation) throws {
        let edits = plan.edits
        let names = edits.map(\.field)
        guard (1...16).contains(edits.count), Set(names).count == names.count,
              Set(names).isSubset(of: Set(observed.emptyFields)),
              edits.allSatisfy({ !$0.text.isEmpty && $0.text.utf8.count <= 1024 &&
                  $0.text.rangeOfCharacter(from: .controlCharacters) == nil }) else {
            throw ComputerControlError.invalidArguments("Expected 1–16 distinct observed fields and single-line values.")
        }
        // Reject stale plans before changing the first field.
        for edit in edits { try checkEmpty(edit.field) }
    }

    mutating func perform(_ edit: Edit) throws {
        try checkEmpty(edit.field)
        try surface.write(edit)
        try verify(edit)
        verified += 1
    }

    func verifyAll(_ plan: FormPlan) throws {
        // Input validation or autofill can change an earlier field.
        for edit in plan.edits { try verify(edit) }
    }

    private func checkEmpty(_ field: String) throws {
        try Task.checkCancellation()
        guard try surface.read(field).isEmpty else {
            throw ComputerControlError.operationFailed("The target is no longer empty. Stopped without overwriting it.")
        }
    }

    private func verify(_ edit: Edit) throws {
        guard try surface.read(edit.field) == edit.text else {
            throw ComputerControlError.operationFailed("Field verification failed. Review changes before continuing.")
        }
    }
}
