// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

enum IntentRekeyOutcome {
    case unchanged
    case updated(IntentKind)
    case cancel
}

@MainActor
extension Intent {
    func rekeyedKind(from oldToken: WindowToken, to newToken: WindowToken) -> IntentRekeyOutcome {
        switch kind {
        case let .focusWindow(token, workspaceId, requestPhase):
            return rekeyedFocusKind(
                from: oldToken, to: newToken,
                token: token, workspaceId: workspaceId, requestPhase: requestPhase
            )
        case var .appTerminationFocusRecovery(payload)
            where payload.departingToken == oldToken || payload.preferredTiledToken == oldToken:
            guard oldToken.pid == newToken.pid else {
                return phase == .pending ? .cancel : .unchanged
            }
            payload.rekey(from: oldToken, to: newToken)
            return .updated(.appTerminationFocusRecovery(payload))
        case var .appRevealFocus(payload) where payload.token == oldToken:
            guard oldToken.pid == newToken.pid else {
                return phase == .pending ? .cancel : .unchanged
            }
            payload.token = newToken
            payload.focusFingerprint.rekey(from: oldToken, to: newToken)
            return .updated(.appRevealFocus(payload))
        default:
            return .unchanged
        }
    }

    private func rekeyedFocusKind(
        from oldToken: WindowToken,
        to newToken: WindowToken,
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        requestPhase: ManagedFocusRequest.Phase
    ) -> IntentRekeyOutcome {
        if oldToken.pid != newToken.pid,
           case let .awaitingSameAppActivation(sourceToken, _) = requestPhase,
           token == oldToken || sourceToken == oldToken
        {
            return .cancel
        }
        let rekeysTarget = token == oldToken
        let rekeyedPhase: ManagedFocusRequest.Phase
        let rekeysSource: Bool
        if case let .awaitingSameAppActivation(sourceToken, isRetry) = requestPhase,
           sourceToken == oldToken
        {
            rekeyedPhase = .awaitingSameAppActivation(sourceToken: newToken, isRetry: isRetry)
            rekeysSource = true
        } else {
            rekeyedPhase = requestPhase
            rekeysSource = false
        }
        guard rekeysTarget || rekeysSource else { return .unchanged }
        return .updated(.focusWindow(
            token: rekeysTarget ? newToken : token,
            workspaceId: workspaceId,
            phase: rekeyedPhase
        ))
    }
}
