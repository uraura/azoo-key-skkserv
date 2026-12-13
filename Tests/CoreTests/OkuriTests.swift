import Testing
@testable import Core

@Suite("splitOkuri")
struct OkuriTests {
    @Test("splits stem and okuri kana candidates")
    func splits() {
        #expect(splitOkuri("かえr")?.stem == "かえ")
        #expect(splitOkuri("かえr")?.okuriKana == ["る", "り"])
        #expect(splitOkuri("かんがe")?.okuriKana == ["え"])
        #expect(splitOkuri("おこなw")?.okuriKana == ["う"])
    }

    @Test("not okuri-ari")
    func notOkuri() {
        #expect(splitOkuri("かみ") == nil)
        #expect(splitOkuri("r") == nil)
        #expect(splitOkuri("abc") == nil)
    }
}
