import Testing
import Foundation
import Logging
@testable import Core

@Suite("ComponentTiming", .enabled(if: ProcessInfo.processInfo.environment["AZOO_TIMING"] == "1"))
struct ComponentTiming {
    @Test @MainActor func distinctReadings() async throws {
        let gap = Double(ProcessInfo.processInfo.environment["AZOO_TIMING_GAP"] ?? "") ?? 0.3
        let server = SKKServer(version: "t", logger: Logger(label: "p"), cacheSize: 0)
        server.prepare()
        func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }
        let cases = [("はし", "ご飯の"), ("かみ", "美容院で"), ("きかい", "工場の"), ("こうえん", "子供と"), ("いし", "本人の"),
                     ("かえr", "家に"), ("はかる", "体重を"), ("あつい", "このお茶は"), ("かk", "手紙を"), ("しんぶん", "朝の")]
        var none: [Double] = [], ctx: [Double] = []
        for (y, c) in cases {
            try await Task.sleep(for: .seconds(gap))
            var t = ContinuousClock.now; _ = server.convert(yomi: y, leftContext: c); ctx.append(ms(ContinuousClock.now - t))
            try await Task.sleep(for: .seconds(gap))
            t = ContinuousClock.now; _ = server.convert(yomi: y); none.append(ms(ContinuousClock.now - t))
        }
        func f(_ xs: [Double]) -> String { "median " + String(format: "%.0f", xs.sorted()[xs.count / 2]) + " ms [" + xs.map { String(format: "%.0f", $0) }.joined(separator: " ") + "]" }
        print("TIMING gap \(gap)s ctx (new reading, no reset): \(f(ctx))")
        print("TIMING gap \(gap)s none (same reading → reset): \(f(none))")
    }
}
