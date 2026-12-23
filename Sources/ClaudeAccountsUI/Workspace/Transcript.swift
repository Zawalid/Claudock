import Foundation

/// A run of text in a transcript message, plain or in mono.
struct TranscriptPiece: Hashable, Sendable {
    var text: String
    var mono = false
}

/// One message of a transcript, as the read only view shows it.
struct TranscriptMessage: Identifiable, Hashable, Sendable {
    enum Speaker: Sendable { case you, claude, tools }

    var id: Int
    var speaker: Speaker
    var pieces: [TranscriptPiece]
    /// Shown in the quiet colour: what Claude did rather than said.
    var quiet = false
    /// The line of the transcript file, to open at what a search found.
    var line = -1
}
