import Foundation
import XCTest

struct PropertySplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var value = state
        value = (value ^ (value >> 30)) &* 0xbf58476d1ce4e5b9
        value = (value ^ (value >> 27)) &* 0x94d049bb133111eb
        return value ^ (value >> 31)
    }

    mutating func int(_ range: ClosedRange<Int>) -> Int {
        let width = UInt64(truncatingIfNeeded: range.upperBound &- range.lowerBound) &+ 1
        if width == 0 { return Int(truncatingIfNeeded: next()) }
        let threshold = (0 &- width) % width
        var value = next()
        while value < threshold { value = next() }
        return range.lowerBound &+ Int(truncatingIfNeeded: value % width)
    }
}

struct Gen<Value> {
    let sample: (inout PropertySplitMix64) -> Value

    init(_ sample: @escaping (inout PropertySplitMix64) -> Value) { self.sample = sample }

    func map<Output>(_ transform: @escaping (Value) -> Output) -> Gen<Output> {
        Gen<Output> { transform(sample(&$0)) }
    }

    func array(_ length: ClosedRange<Int>) -> Gen<[Value]> {
        Gen<[Value]> { random in
            (0..<random.int(length)).map { _ in sample(&random) }
        }
    }
}

extension Gen where Value == Int {
    static func int(_ range: ClosedRange<Int>) -> Self { Self { $0.int(range) } }
}

enum Shrink {
    /// Every candidate is closer to the target. Distance is unsigned to support both Int extremes.
    static func int(_ value: Int, toward target: Int = 0) -> [Int] {
        guard value != target else { return [] }
        let distance = value > target ? UInt(bitPattern: value &- target) : UInt(bitPattern: target &- value)
        var result = [target]
        var step = distance / 2
        while step > 0 {
            let offset = Int(bitPattern: step)
            result.append(value > target ? value &- offset : value &+ offset)
            step /= 2
        }
        return result
    }

    static func array<T>(_ values: [T], elements: (T) -> [T] = { _ in [] }) -> [[T]] {
        var result: [[T]] = []
        var length = values.count
        while length > 0 {
            for start in stride(from: 0, through: values.count - length, by: length) {
                var candidate = values
                candidate.removeSubrange(start..<(start + length))
                result.append(candidate)
            }
            length /= 2
        }
        for index in values.indices {
            for replacement in elements(values[index]) {
                var candidate = values
                candidate[index] = replacement
                result.append(candidate)
            }
        }
        return result
    }

    static func string(_ value: String) -> [String] {
        array(Array(value)).map { String($0) }
    }
}

private struct PropertyViolation: Error, CustomStringConvertible {
    let description: String
}

/// Throw so the runner can evaluate each shrinking candidate without emitting an XCTest failure.
func propertyRequire(_ condition: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String)
    throws
{
    if try !condition() { throw PropertyViolation(description: message()) }
}

func propertyUnwrap<Value>(
    _ value: @autoclosure () throws -> Value?,
    _ label: String = #function
) throws -> Value {
    guard let unwrapped = try value() else { throw PropertyViolation(description: "Missing value in \(label)") }
    return unwrapped
}

struct PropertyCounterexample<Value> {
    let seed: UInt64
    let trial: Int
    let value: Value
    let reason: Error
}

func checkProperty<Value>(
    seed: UInt64, trials: Int, generator: Gen<Value>, shrink: (Value) -> [Value],
    property: (Value) throws -> Void
) -> PropertyCounterexample<Value>? {
    precondition(trials > 0)
    var random = PropertySplitMix64(seed: seed)
    for trial in 1...trials {
        var current = generator.sample(&random)
        do {
            try property(current)
        } catch {
            var reason = error
            // Restart at every failing reduction. A result is minimal with respect to these shrinkers.
            while let reduction = firstFailing(shrink(current), property: property) {
                (current, reason) = reduction
            }
            return PropertyCounterexample(seed: seed, trial: trial, value: current, reason: reason)
        }
    }
    return nil
}

private func firstFailing<Value>(
    _ candidates: [Value], property: (Value) throws -> Void
) -> (Value, Error)? {
    for candidate in candidates {
        do { try property(candidate) }
        catch { return (candidate, error) }
    }
    return nil
}

func forAll<Value>(
    seed: UInt64, trials: Int = 120, _ generator: Gen<Value>, shrink: (Value) -> [Value],
    file: StaticString = #filePath, line: UInt = #line, property: (Value) throws -> Void
) {
    let override = ProcessInfo.processInfo.environment["CUTGOOD_PROPERTY_SEED"]
    guard let effectiveSeed = override.map({ UInt64($0) }) ?? seed else {
        XCTFail("CUTGOOD_PROPERTY_SEED must be an unsigned decimal UInt64", file: file, line: line)
        return
    }
    if let failure = checkProperty(
        seed: effectiveSeed, trials: trials, generator: generator, shrink: shrink, property: property
    ) {
        XCTFail(
            "Seed \(failure.seed), trial \(failure.trial)/\(trials), shrunk input \(String(reflecting: failure.value)): \(failure.reason)",
            file: file, line: line
        )
    }
}
