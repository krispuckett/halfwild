import Foundation

// Split out of AudioBubble.swift, so other code can build a quote's plain words with it.

/// A voice memo's words beside its player: the transcript, without the "Voice memo" label a
/// memo with no words carries.
enum VoiceMemoText {
    static func words(_ body: String) -> String {
        if body == "Voice memo" { return "" }
        if body.hasPrefix("Voice memo: ") { return String(body.dropFirst("Voice memo: ".count)) }
        return body
    }
}
