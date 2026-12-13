// SPDX-License-Identifier: MIT

import Foundation

/// Supplies the text to the left of the cursor in the frontmost app, read at request time.
///
/// Called on the main actor once per conversion request. The text must not be logged or stored.
public typealias LeftContextProvider = @MainActor @Sendable () -> LeftContextRead

public enum LeftContextRead: Sendable {
    /// Raw text before the cursor. It may still contain the IME's inline preedit (`▽はし`).
    case text(String)
    /// No context for this field (policy, unsupported app, cursor at start, ...).
    case none
    /// The app was momentarily busy and could not answer. The server may then reuse a result
    /// it just computed with context for the same reading.
    case unavailable
}

/// Default number of characters of left context passed to the model.
public let defaultLeftContextLength = 100

/// Turns raw text-before-cursor into the left context given to Zenzai.
///
/// - Drops the SKK inline preedit: everything from the last `▽` / `▼` marker on
///   (macSKK shows the reading being converted as `▽よみ` in the text field).
/// - Drops a trailing copy of the reading itself, in case an app exposes the marked text
///   without the marker.
/// - Keeps only the current paragraph (text after the last blank line); line breaks inside
///   it are removed, so short lines in a chat box still give context.
/// - Keeps at most `maxLength` characters, the ones nearest the cursor.
///
/// Returns nil when nothing is left.
public func sanitizeLeftContext(_ raw: String, yomi: String, maxLength: Int = defaultLeftContextLength) -> String? {
    guard maxLength > 0 else { return nil }
    var text = Substring(raw)

    if let marker = text.lastIndex(where: { $0 == "▽" || $0 == "▼" }) {
        text = text[..<marker]
    }
    if !yomi.isEmpty, text.hasSuffix(yomi) {
        text = text.dropLast(yomi.count)
    }
    // Start of the current paragraph: after the last line break that follows a blank line.
    let lines = text.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
    var paragraph: [Substring] = []
    for line in lines.reversed() {
        if line.allSatisfy({ $0.isWhitespace }) && !paragraph.isEmpty { break }
        paragraph.insert(line, at: 0)
    }
    let joined = paragraph
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .joined()
        .suffix(maxLength)
    return joined.isEmpty ? nil : String(joined)
}
