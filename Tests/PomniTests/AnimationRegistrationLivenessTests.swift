// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import Pomni
import XCTest

@MainActor
final class AnimationRegistrationLivenessTests: XCTestCase {
    func testNiriTickRemovesRegistrationWhenControllerIsGone() {
        let handler = NiriLayoutHandler(controller: nil)
        let displayId: CGDirectDisplayID = 981_001
        handler.scrollAnimationByDisplay[displayId] = WorkspaceDescriptor.ID()

        handler.tickScrollAnimation(targetTime: 0, displayId: displayId)

        XCTAssertNil(handler.scrollAnimationByDisplay[displayId])
    }
}
