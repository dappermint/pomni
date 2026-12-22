// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

enum CLIRuntimeOutput {
    static func reportParseError(_ error: CLIParseError, format: CLIOutputFormat) -> Int32 {
        writeLocalFailure(
            try? CLIRenderer.parseErrorOutput(error, format: format),
            outputFormat: format,
            code: .invalidArguments,
            exitCode: .invalidArguments,
            fallbackMessage: CLIParser.usageText
        )
        return CLIExitCode.invalidArguments.rawValue
    }

    static func report(_ error: Error, format: CLIOutputFormat) -> Int32 {
        if isTransportError(error) {
            writeLocalFailure(
                try? CLIRenderer.transportErrorOutput(error, format: format),
                outputFormat: format,
                code: .transportFailure,
                exitCode: .transportFailure,
                fallbackMessage: "pomnictl: \(error)"
            )
            return CLIExitCode.transportFailure.rawValue
        }
        return reportInternalError(error, format: format)
    }

    static func reportInternalError(_ error: Error, format: CLIOutputFormat) -> Int32 {
        writeLocalFailure(
            try? CLIRenderer.internalErrorOutput(error, format: format),
            outputFormat: format,
            code: .internalError,
            exitCode: .internalError,
            fallbackMessage: "pomnictl: \(error)"
        )
        return CLIExitCode.internalError.rawValue
    }

    private static func writeLocalFailure(
        _ rendered: CLIRenderedOutput?,
        outputFormat: CLIOutputFormat,
        code: CLILocalErrorCode,
        exitCode: CLIExitCode,
        fallbackMessage: String
    ) {
        if let rendered {
            CLIRenderer.write(rendered)
            return
        }

        if outputFormat.prefersJSON {
            FileHandle.standardOutput.write(
                minimalJSONFailure(code: code, exitCode: exitCode, message: fallbackMessage)
            )
            return
        }

        let text = fallbackMessage.hasSuffix("\n") ? fallbackMessage : fallbackMessage + "\n"
        FileHandle.standardError.write(Data(text.utf8))
    }

    private static func minimalJSONFailure(
        code: CLILocalErrorCode,
        exitCode: CLIExitCode,
        message: String
    ) -> Data {
        let escapedMessage = message
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
        let json = """
        {
          "code" : "\(code.rawValue)",
          "exitCode" : \(exitCode.rawValue),
          "message" : "\(escapedMessage)",
          "ok" : false,
          "source" : "cli",
          "status" : "error"
        }
        """
        return Data((json + "\n").utf8)
    }

    static func isTransportError(_ error: Error) -> Bool {
        if error is POSIXError {
            return true
        }
        return (error as NSError).domain == NSPOSIXErrorDomain
    }
}
