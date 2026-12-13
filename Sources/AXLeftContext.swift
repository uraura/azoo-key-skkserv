// SPDX-License-Identifier: MIT
//
// Reads the text to the left of the cursor in the focused text field, via the macOS
// Accessibility API, for `--context ax`. This is the only file that touches AX.
//
// What it reads, and when:
//   - Only when called, i.e. once per skkserv conversion request ("1<yomi> ").
//   - Only the focused UI element (asked of the system-wide element, or, if that fails, of
//     the app owning the frontmost window, found by its PID in the window list): no walking
//     of the UI tree, no other elements, windows or apps. Window titles are not read.
//   - Only these attributes of that element: role, subrole, the selected text range
//     (the cursor position) and the string for a range of at most `maxLength` UTF-16
//     units ending at the cursor (kAXStringForRangeParameterizedAttribute). It never
//     reads the whole value of the field.
//   - Never performs AX actions or sets attributes.
//
// When the app cannot answer at conversion time (it is typically blocked waiting for the IME,
// which is waiting for this server), the text read for an earlier request in the same app
// within the last 2 seconds is used instead. That text is kept only in memory, for at most
// 2 seconds, and is never logged or written anywhere.
//
// It returns nothing when: the process is not trusted for Accessibility, the focused
// element is a secure (password) field, the app is on the denylist or not on the
// allowlist, the element does not support reading a range, or any call fails or times out.
// The returned text is not logged or stored by the caller.

#if canImport(ApplicationServices) && canImport(AppKit)
import AppKit
import ApplicationServices

struct AXLeftContextReader: Sendable {
    /// Apps never read from: password managers, the keychain, terminals, and the IME itself.
    static let defaultDenylist: Set<String> = [
        // password managers / credentials
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.agilebits.onepassword-osx",
        "com.bitwarden.desktop",
        "com.lastpass.LastPass",
        "in.sinew.Enpass-Desktop",
        "com.dashlane.dashlanephonefinal",
        "org.keepassxc.keepassxc",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.apple.systempreferences",
        "com.apple.SecurityAgent",
        "com.apple.loginwindow",
        // terminals (shell history, secrets on screen)
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "net.kovidgoyal.kitty",
        "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable",
        "io.alacritty",
        "org.alacritty",
        "com.github.wez.wezterm",
        "co.zeit.hyper",
        // the IME
        "net.mtgto.inputmethod.macSKK",
    ]

    /// UTF-16 units requested before the cursor. The caller passes a little more than the
    /// context length so the inline preedit (`▽よみ`) can be stripped afterwards.
    let maxLength: Int
    /// If non-nil, only these bundle identifiers are read (the denylist still applies).
    let allowlist: Set<String>?
    let denylist: Set<String>
    /// Per-call AX messaging timeout, so an unresponsive app cannot stall conversion.
    let timeout: Float = 0.05

    /// Whether this process has the Accessibility grant. With `prompt`, macOS shows its
    /// "allow in System Settings" dialog if the grant is missing.
    static func isTrusted(prompt: Bool) -> Bool {
        // Value of kAXTrustedCheckOptionPrompt (a global var Swift 6 refuses to read).
        let key = "AXTrustedCheckOptionPrompt"
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    /// Outcome of one read. `skipped` carries a reason for the opt-in status log; it never
    /// contains text from the app.
    enum Outcome {
        case text(String, app: String, pid: pid_t, path: String)
        case skipped(String, app: String?)
        /// The app could not answer in time; the caller may fall back to a recent result.
        case busy
    }

    func readWithOutcome() -> Outcome {
        guard AXIsProcessTrusted() else { return .skipped("not trusted for Accessibility", app: nil) }

        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, timeout)
        var focusedValue: CFTypeRef?
        var path = "system"
        var focusError = AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedValue)
        if focusError != .success {
            // In a launchd-started server every system-wide query fails at once with
            // kAXErrorCannotComplete. Ask the app owning the frontmost normal window for its
            // focused element instead (still only that one element). The window list is always
            // current, unlike NSWorkspace.frontmostApplication in a process without a run loop.
            path = "app"
            if let pid = Self.frontmostWindowOwnerPID() {
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, timeout)
                focusError = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focusedValue)
            }
        }
        if focusError == .cannotComplete { return .busy }
        guard focusError == .success, let focusedValue, CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else {
            return .skipped("no focused element (AXError \(focusError.rawValue))", app: nil)
        }
        let focused = focusedValue as! AXUIElement
        AXUIElementSetMessagingTimeout(focused, timeout)

        // App policy, decided before reading anything from the element itself.
        var pid: pid_t = 0
        guard AXUIElementGetPid(focused, &pid) == .success,
              let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        else { return .skipped("unknown app", app: nil) }
        if denylist.contains(bundleID) { return .skipped("denylisted app", app: bundleID) }
        if let allowlist, !allowlist.contains(bundleID) { return .skipped("app not in allowlist", app: bundleID) }

        // Never read secure text fields.
        let role: String? = attribute(focused, kAXRoleAttribute)
        let subrole: String? = attribute(focused, kAXSubroleAttribute)
        let secure = kAXSecureTextFieldSubrole as String
        if role == secure || subrole == secure { return .skipped("secure text field", app: bundleID) }

        // Cursor position (UTF-16 offset). A non-empty selection uses its start.
        guard let rangeValue: AXValue = attribute(focused, kAXSelectedTextRangeAttribute),
              AXValueGetType(rangeValue) == .cfRange
        else { return .skipped("no selected text range (role \(role ?? "?"))", app: bundleID) }
        var selection = CFRange()
        guard AXValueGetValue(rangeValue, .cfRange, &selection) else {
            return .skipped("bad selected text range", app: bundleID)
        }
        guard selection.location > 0 else { return .skipped("cursor at start", app: bundleID) }

        // Only the `maxLength` units ending at the cursor.
        let length = min(selection.location, maxLength)
        var range = CFRange(location: selection.location - length, length: length)
        guard let param = AXValueCreate(.cfRange, &range) else { return .skipped("bad range", app: bundleID) }
        var result: CFTypeRef?
        let error = AXUIElementCopyParameterizedAttributeValue(
            focused, kAXStringForRangeParameterizedAttribute as CFString, param, &result
        )
        if error == .cannotComplete { return .busy }
        guard error == .success, let text = result as? String else {
            return .skipped("string-for-range unsupported (AXError \(error.rawValue), role \(role ?? "?"))", app: bundleID)
        }
        return .text(text, app: bundleID, pid: pid, path: path)
    }

    /// PID of the owner of the frontmost on-screen window at the normal window layer.
    /// Only the owner PID and layer are read; window titles and contents are not.
    static func frontmostWindowOwnerPID() -> pid_t? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for window in windows where (window[kCGWindowLayer as String] as? Int) == 0 {
            if let pid = window[kCGWindowOwnerPID as String] as? pid_t { return pid }
        }
        return nil
    }

    private func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success,
              let value
        else { return nil }
        // AXUIElement / AXValue are CF types; a conditional cast always succeeds for CF types,
        // so compare type IDs explicitly.
        if T.self == AXUIElement.self {
            return CFGetTypeID(value) == AXUIElementGetTypeID() ? (value as! T) : nil
        }
        if T.self == AXValue.self {
            return CFGetTypeID(value) == AXValueGetTypeID() ? (value as! T) : nil
        }
        return value as? T
    }
}
/// Holds the last text read, for at most `lifetime`, to answer when the app is busy.
/// In memory only; never logged or persisted.
@MainActor final class RecentLeftContext {
    let lifetime: Duration = .seconds(2)
    private var last: (text: String, pid: pid_t, time: ContinuousClock.Instant)?

    func store(_ text: String, pid: pid_t) {
        last = (text, pid, .now)
    }

    /// The held text if it is fresh and from the app that owns the frontmost window now.
    /// Expired text is dropped.
    func take(currentPID: pid_t?) -> String? {
        guard let entry = last else { return nil }
        guard ContinuousClock.now - entry.time < lifetime else {
            last = nil
            return nil
        }
        return entry.pid == currentPID ? entry.text : nil
    }
}
#endif
