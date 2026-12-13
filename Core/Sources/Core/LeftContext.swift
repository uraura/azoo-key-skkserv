// SPDX-License-Identifier: MIT

import Foundation

/// Supplies the text to the left of the cursor in the frontmost app, read at request time.
///
/// Called on the main actor once per conversion request. Returns the raw text before the
/// cursor (it may still contain the IME's inline preedit such as `▽はし`), or nil when no
/// context is available. The value must not be logged or stored.
public typealias LeftContextProvider = @MainActor @Sendable () -> String?

/// Default number of characters of left context passed to the model.
public let defaultLeftContextLength = 100

/// Turns raw text-before-cursor into the left context given to Zenzai.
///
/// - Drops the SKK inline preedit: everything from the last `▽` / `▼` marker on
///   (macSKK shows the reading being converted as `▽よみ` in the text field).
/// - Drops a trailing copy of the reading itself, in case an app exposes the marked text
///   without the marker.
/// - Keeps only the current line/paragraph (text after the last line break).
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
    if let lineBreak = text.lastIndex(where: { $0.isNewline }) {
        text = text[text.index(after: lineBreak)...]
    }
    text = text.suffix(maxLength)

    let trimmed = text.trimmingCharacters(in: .whitespaces)
    return trimmed.isEmpty ? nil : trimmed
}
