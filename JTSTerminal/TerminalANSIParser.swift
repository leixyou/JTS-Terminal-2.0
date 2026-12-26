//
//  TerminalANSIParser.swift
//  JTSTerminal
//
//  Created by Codex on 2026/4/30.
//

import Foundation

enum TerminalTranscriptDelta: Equatable {
    case none
    case append(String)
    case reset(String)
}

struct TerminalTranscriptDeltaTracker {
    private(set) var lastTranscript = ""

    mutating func update(_ transcript: String) -> TerminalTranscriptDelta {
        defer {
            lastTranscript = transcript
        }

        guard transcript != lastTranscript else {
            return .none
        }

        guard transcript.hasPrefix(lastTranscript) else {
            return .reset(transcript)
        }

        return .append(String(transcript.dropFirst(lastTranscript.count)))
    }

    mutating func reset() {
        lastTranscript = ""
    }
}
