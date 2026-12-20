// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import Pomni
import XCTest

final class SystemStatsSamplerTests: XCTestCase {
    func testCPUUsageRequiresBothSamplesAndPositiveElapsedTicks() {
        let initial = CPUTicks(busy: 1, idle: 1)
        let same = CPUTicks(busy: 500, idle: 500)
        let previous = CPUTicks(busy: 1000, idle: 3000)
        let current = CPUTicks(busy: 1300, idle: 3900)
        let cases: [(String, CPUTicks?, CPUTicks?, Double?)] = [
            ("elapsed", previous, current, 0.25), ("no delta", same, same, nil),
            ("no baseline", nil, initial, nil), ("no current sample", initial, nil, nil)
        ]
        for (name, before, after, expected) in cases {
            XCTAssertEqual(SystemStatsSampler.cpuUsage(previous: before, current: after), expected, name)
        }
    }

    func testMemoryUsedFormula() {
        XCTAssertEqual(
            SystemStatsSampler.memoryUsed(activePages: 100, wiredPages: 50, compressedPages: 25, pageSize: 16384),
            175 * 16384
        )
    }

    func testMemoryPressureMapping() {
        XCTAssertEqual(SystemStatsSampler.pressureLevel(fromSysctlValue: 1), .normal)
        XCTAssertEqual(SystemStatsSampler.pressureLevel(fromSysctlValue: 2), .warning)
        XCTAssertEqual(SystemStatsSampler.pressureLevel(fromSysctlValue: 4), .critical)
        XCTAssertNil(SystemStatsSampler.pressureLevel(fromSysctlValue: 0))
        XCTAssertNil(SystemStatsSampler.pressureLevel(fromSysctlValue: 3))
        XCTAssertNil(SystemStatsSampler.pressureLevel(fromSysctlValue: -1))
        XCTAssertNil(SystemStatsSampler.pressureLevel(fromSysctlValue: nil))
    }

    func testDashboardFormattingHelpers() {
        XCTAssertEqual(SystemStatsView.percentText(0.246, locale: Locale(identifier: "en_US_POSIX")), "25%")
        XCTAssertEqual(SystemStatsView.percentText(nil), "—")
        XCTAssertEqual(SystemStatsView.uptimeText(65), "1m")
        XCTAssertEqual(SystemStatsView.uptimeText(3665), "1h 1m")
        XCTAssertEqual(SystemStatsView.uptimeText(90065), "1d 1h 1m")
        XCTAssertEqual(SystemStatsView.fraction(used: 25, total: 100), 0.25)
        XCTAssertEqual(SystemStatsView.fraction(used: 150, total: 100), 1)
        XCTAssertNil(SystemStatsView.fraction(used: 1, total: 0))
    }
}
