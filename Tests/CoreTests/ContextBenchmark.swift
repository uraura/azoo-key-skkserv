import Testing
import Foundation
import Logging
@testable import Core

/// Reproducible check of what left context does to ranking and latency.
///
/// Injects context directly (no Accessibility API). Skipped unless AZOO_BENCH=1:
///
///     AZOO_BENCH=1 swift test --filter ContextBenchmark
///     AZOO_BENCH=1 AZOO_BENCH_WEIGHT=.build/models/zenz-v3.2-xsmall.gguf swift test --filter ContextBenchmark
///
/// Optional: AZOO_BENCH_RUNS (default 10), AZOO_BENCH_INFERENCE_LIMIT (default 3, the CLI default),
/// AZOO_BENCH_RERANK (default 8; 0 disables model reranking).
@Suite("ContextBenchmark", .enabled(if: ProcessInfo.processInfo.environment["AZOO_BENCH"] == "1"))
struct ContextBenchmark {
    struct Case {
        let yomi: String
        let contexts: [String?]
    }

    static let cases: [Case] = [
        Case(yomi: "はし", contexts: [nil, "川の", "ご飯の", "橋を渡る前に", "ご飯を食べるので", "机の"]),
        Case(yomi: "かみ", contexts: [nil, "コピー用の", "美容院で", "神社で"]),
        Case(yomi: "きかい", contexts: [nil, "工場の", "またの"]),
        Case(yomi: "こうえん", contexts: [nil, "子供と", "教授の", "劇団の"]),
        Case(yomi: "いし", contexts: [nil, "病院の", "本人の", "道端の"]),
        Case(yomi: "かえる", contexts: [nil, "池の", "家に"]),
        Case(yomi: "はかる", contexts: [nil, "体重を", "時間を", "解決を"]),
        Case(yomi: "あつい", contexts: [nil, "今日は", "このお茶は", "この本は"]),
        Case(yomi: "かk", contexts: [nil, "手紙を", "絵を"]),
    ]

    @Test @MainActor func rankingAndLatency() {
        let env = ProcessInfo.processInfo.environment
        let weight = env["AZOO_BENCH_WEIGHT"].map { URL(fileURLWithPath: $0) }
        let runs = Int(env["AZOO_BENCH_RUNS"] ?? "") ?? 10
        let inferenceLimit = Int(env["AZOO_BENCH_INFERENCE_LIMIT"] ?? "") ?? 3

        let rerank = Int(env["AZOO_BENCH_RERANK"] ?? "") ?? 8
        let server = SKKServer(version: "bench", logger: Logger(label: "bench"), weightURL: weight, rerankCount: rerank, cacheSize: 0)
        server.prepare()

        print("weight: \((weight ?? bundledZenzWeightURL).lastPathComponent), inferenceLimit: \(inferenceLimit), rerank: \(rerank), runs: \(runs)")
        print("| yomi | left context | top 3 | 1st (cold) ms | median ms | p90 ms |")
        print("|---|---|---|---:|---:|---:|")
        var noContext: [Double] = []
        var withContext: [Double] = []
        var coldNoContext: [Double] = []
        var coldWithContext: [Double] = []
        for c in Self.cases {
            for ctx in c.contexts {
                var top: [String] = []
                var times: [Double] = []
                for _ in 0..<runs {
                    let start = ContinuousClock.now
                    top = server.convert(yomi: c.yomi, leftContext: ctx, inferenceLimit: inferenceLimit)
                    let d = ContinuousClock.now - start
                    times.append(Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000)
                }
                let cold = times[0]
                if ctx == nil { coldNoContext.append(cold) } else { coldWithContext.append(cold) }
                times.sort()
                if ctx == nil { noContext += times } else { withContext += times }
                let median = times[times.count / 2]
                let p90 = times[min(times.count - 1, Int(Double(times.count) * 0.9))]
                print("| \(c.yomi) | \(ctx ?? "(none)") | \(top.prefix(3).joined(separator: " ")) | \(String(format: "%.1f", cold)) | \(String(format: "%.1f", median)) | \(String(format: "%.1f", p90)) |")
            }
        }
        func summary(_ xs: [Double]) -> String {
            let s = xs.sorted()
            return String(format: "median %.1f ms, p90 %.1f ms, max %.1f ms (n=%d)", s[s.count / 2], s[min(s.count - 1, Int(Double(s.count) * 0.9))], s.last!, s.count)
        }
        print("no context:   \(summary(noContext))")
        print("with context: \(summary(withContext))")
        print("cold (1st call) no context:   \(summary(coldNoContext))")
        print("cold (1st call) with context: \(summary(coldWithContext))")
    }
}
