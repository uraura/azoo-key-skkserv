import Testing
@testable import Core

@Suite("sanitizeLeftContext")
struct LeftContextTests {
    @Test("drops the SKK inline preedit")
    func dropsPreedit() {
        #expect(sanitizeLeftContext("川の▽はし", yomi: "はし") == "川の")
        #expect(sanitizeLeftContext("川の▼箸", yomi: "はし") == "川の")
    }

    @Test("drops a trailing copy of the reading when there is no marker")
    func dropsTrailingYomi() {
        #expect(sanitizeLeftContext("川のはし", yomi: "はし") == "川の")
    }

    @Test("keeps the current paragraph, joining its lines")
    func currentParagraph() {
        #expect(sanitizeLeftContext("前の段落。\n\nご飯を\n食べるときの▽はし", yomi: "はし") == "ご飯を食べるときの")
        #expect(sanitizeLeftContext("一行目\n二行目の▽はし", yomi: "はし") == "一行目二行目の")
    }

    @Test("caps length, keeping the characters nearest the cursor")
    func capsLength() {
        #expect(sanitizeLeftContext("あいうえおかきくけこ▽はし", yomi: "はし", maxLength: 3) == "くけこ")
    }

    @Test("returns nil when nothing is left")
    func empty() {
        #expect(sanitizeLeftContext("▽はし", yomi: "はし") == nil)
        #expect(sanitizeLeftContext("前の段落\n\n", yomi: "はし") == nil)
        #expect(sanitizeLeftContext("あいう", yomi: "はし", maxLength: 0) == nil)
    }
}
