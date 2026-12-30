import Foundation

/// A small arithmetic grammar. Never evaluate model-supplied scripts or predicates.
struct LocalArithmetic {
    private var bytes: ArraySlice<UInt8>

    init(_ input: String) throws {
        guard input.utf8.count <= 512 else { throw LocalToolError.tooLarge }
        bytes = Array(input.utf8)[...]
    }

    mutating func calculate() throws -> Double {
        let answer = try expression(depth: 0)
        spaces()
        guard bytes.isEmpty, answer.isFinite else { throw LocalToolError.invalid }
        return answer
    }

    private mutating func spaces() {
        while let byte = bytes.first, [9, 10, 13, 32].contains(byte) { bytes.removeFirst() }
    }

    private mutating func take(_ byte: UInt8) -> Bool {
        spaces()
        guard bytes.first == byte else { return false }
        bytes.removeFirst()
        return true
    }

    private mutating func expression(depth: Int) throws -> Double {
        var result = try product(depth: depth)
        while true {
            if take(43) { result += try product(depth: depth) }
            else if take(45) { result -= try product(depth: depth) }
            else { return result }
        }
    }

    private mutating func product(depth: Int) throws -> Double {
        var result = try factor(depth: depth)
        while true {
            if take(42) { result *= try factor(depth: depth) }
            else if take(47) { result /= try factor(depth: depth) }
            else { return result }
        }
    }

    private mutating func factor(depth: Int) throws -> Double {
        guard depth < 32 else { throw LocalToolError.invalid }
        if take(45) { return try -factor(depth: depth + 1) }
        if take(43) { return try factor(depth: depth + 1) }
        if take(40) {
            let value = try expression(depth: depth + 1)
            guard take(41) else { throw LocalToolError.invalid }
            return value
        }
        let digits = bytes.prefix { (48...57).contains($0) || $0 == 46 }
        guard let number = Double(String(decoding: digits, as: UTF8.self)), number.isFinite else {
            throw LocalToolError.invalid
        }
        bytes.removeFirst(digits.count)
        return number
    }
}
