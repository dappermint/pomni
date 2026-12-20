// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import XCTest

let failureBound: TimeInterval = 30

func floatStored<T: BinaryFloatingPoint>(_ value: T) -> T {
    T(Float(value))
}

extension BinaryFloatingPoint {
    static func rounding(operations: Int, at magnitude: Self) -> Self {
        Self(operations) * abs(magnitude).ulp
    }

    static func floatRounding(operations: Int, at magnitude: Self) -> Self {
        Self(operations) * Self(abs(Float(magnitude)).ulp)
    }
}

struct MissingTestPrerequisite: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

func boundedChanges() -> (changes: AsyncStream<Void>, changed: AsyncStream<Void>.Continuation) {
    let (changes, changed) = AsyncStream.makeStream(of: Void.self)
    DispatchQueue.main.asyncAfter(deadline: .now() + failureBound) { changed.finish() }
    return (changes, changed)
}

extension AsyncStream<Void> {
    @MainActor
    func wait(
        _ description: @autoclosure () -> String = "",
        file: StaticString = #filePath,
        line: UInt = #line,
        arming arm: () -> Void = {},
        until condition: () -> Bool
    ) async {
        var iterator = makeAsyncIterator()
        while !condition() {
            arm()
            guard await iterator.next() != nil else {
                let detail = description()
                XCTFail(
                    "The condition did not hold when the changes ended\(detail.isEmpty ? "" : ": \(detail)")",
                    file: file,
                    line: line
                )
                return
            }
        }
    }
}

struct LayoutChangeMissing: Error, CustomStringConvertible {
    var description: String {
        "no change arrived"
    }
}

extension AsyncStream<Void>.Iterator {
    mutating func change(file: StaticString = #filePath, line: UInt = #line) async throws {
        guard await next() != nil else {
            XCTFail("No change arrived before the stream ended", file: file, line: line)
            throw LayoutChangeMissing()
        }
    }
}
