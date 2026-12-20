// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct PomniFocus: Equatable {
    let workspace: String
    let app: String
    let title: String

    init(projection: WorkspaceBarProjection) {
        let active = projection.items.first(where: \.isFocused)
        let window = active?.windows.first(where: \.isFocused)
        workspace = active?.name ?? ""
        app = window?.appName ?? ""
        title = window?.allWindows.first(where: \.isFocused)?.title ?? ""
    }

    func render(_ template: String) -> String {
        // Only substitute placeholders from the template. Window titles are always literal.
        template.replacing(/\{(workspace|app|title)\}/) { match in
            switch match.1 {
            case "workspace": workspace
            case "app": app
            default: title
            }
        }
    }
}
