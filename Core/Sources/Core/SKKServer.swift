// SPDX-License-Identifier: MIT

import Foundation
import NIOCore
import NIOPosix
import KanaKanjiConverterModuleWithDefaultDictionary
import Logging

/// The zenz-v3 weight bundled with Core (fetched by scripts/fetch-model.sh).
public var bundledZenzWeightURL: URL {
    Bundle.module.url(forResource: "zenz-v3", withExtension: "gguf")!
}

private func createZenzaiMode(weightURL: URL, inferenceLimit: Int, leftContext: String?) -> ConvertRequestOptions.ZenzaiMode {
    return .on(
        weight: weightURL,
        inferenceLimit: inferenceLimit,
        personalizationMode: nil,
        versionDependentMode: .v3(.init(leftSideContext: leftContext, maxLeftSideContextLength: leftContext?.count))
    )
}

private func createConvertOption(weightURL: URL, inferenceLimit: Int, version: String, leftContext: String? = nil, requireJapanesePrediction: Bool = false) -> ConvertRequestOptions {
    return ConvertRequestOptions(
        // 日本語予測変換
        requireJapanesePrediction: requireJapanesePrediction,
        // 英語予測変換
        requireEnglishPrediction: false,
        // 入力言語
        keyboardLanguage: .ja_JP,
        // 学習タイプ
        learningType: .nothing,
        // TODO: 扱いについて検討
        memoryDirectoryURL: URL(fileURLWithPath: ""),
        sharedContainerURL: URL(fileURLWithPath: ""),
        textReplacer: .withDefaultEmojiDictionary(),
        specialCandidateProviders: KanaKanjiConverter.defaultSpecialCandidateProviders,
        zenzaiMode: createZenzaiMode(weightURL: weightURL, inferenceLimit: inferenceLimit, leftContext: leftContext),
        metadata: .init(versionString: version)
    )
}

/// 送り仮名の子音(SKKの送りありエントリの末尾のローマ字)から補う送り仮名の候補。ウ段を先に試す。
private let okuriKanaByConsonant: [Character: [String]] = [
    "k": ["く", "き"], "s": ["す", "し"], "t": ["つ", "ち"], "n": ["ぬ", "に"], "h": ["ふ", "ひ"],
    "m": ["む", "み"], "y": ["ゆ"], "r": ["る", "り"], "w": ["う"], "g": ["ぐ", "ぎ"],
    "z": ["ず", "じ"], "j": ["じ"], "d": ["づ", "ぢ"], "b": ["ぶ", "び"], "p": ["ぷ", "ぴ"],
    "a": ["あ"], "i": ["い"], "u": ["う"], "e": ["え"], "o": ["お"],
]

/// `かえr` → (`かえ`, [`る`, `り`])。送りありでなければnil。
func splitOkuri(_ yomi: String) -> (stem: String, okuriKana: [String])? {
    guard let last = yomi.last, let kana = okuriKanaByConsonant[last] else { return nil }
    let stem = String(yomi.dropLast())
    guard let stemLast = stem.last, ("ぁ"..."ゖ").contains(stemLast) || stemLast == "ー" else { return nil }
    return (stem, kana)
}

private func readingVariants(_ yomi: String) -> Set<String> {
    yomi.applyingTransform(.hiraganaToKatakana, reverse: false)
        .map { katakana in katakana != yomi ? Set([yomi, katakana]) : Set([yomi]) }
        ?? Set([yomi])
}

private func sanitizeYomi(yomi: String) -> String {
    return yomi.trimmingCharacters(in: .whitespacesAndNewlines)
        .replacing(/([ぁ-ん])[a-z]$/) { matches in matches.1 }
}

/// Mutable per-server state (the struct itself is immutable).
@MainActor final class ConversionState {
    var cache: [(key: Int, candidates: [String])] = []
    /// Results computed with context in the last few seconds, by reading. Holds no context text.
    var recentWithContext: [String: (time: ContinuousClock.Instant, candidates: [String])] = [:]
    #if canImport(llama)
    var scorer: ZenzScorer?
    #endif
    var scorerFailed = false
}

@MainActor public struct SKKServer {
    let allocator = ByteBufferAllocator()
    let converter: KanaKanjiConverter
    let version: String
    let logger: Logger
    let weightURL: URL
    /// How many top candidates to rescore with the model when there is left context (0 = off).
    let rerankCount: Int
    /// Number of recent results kept for repeated requests (0 = no cache).
    let cacheSize: Int
    let state = ConversionState()

    public init(version: String, logger: Logger, weightURL: URL? = nil, rerankCount: Int = 8, cacheSize: Int = 16) {
        self.version = version
        self.logger = logger
        self.weightURL = weightURL ?? bundledZenzWeightURL
        self.rerankCount = rerankCount
        self.cacheSize = cacheSize
        // コンバータ初期化
        converter = KanaKanjiConverter.withDefaultDictionary()
    }

    public func prepare() {
        // HACK: ダミーリクエストを送信してモデルを先読みしておく
        var dummyComposingText = ComposingText()
        dummyComposingText.insertAtCursorPosition("もでるさきよみ", inputStyle: .direct)
        let convertOption = createConvertOption(weightURL: weightURL, inferenceLimit: 1, version: version)
        _ = converter.requestCandidates(dummyComposingText, options: convertOption)
    }

    /**
      * SKKServを起動する。
      *
      * Taskの中でrunServerを実行しTask.cancel()を呼び出すことでサーバーを停止できる。
      *
      * ```swift
      * // SKKServを起動
      * let task = Task {
      *     do {
      *         try await run()
      *     } catch is CancellationError {
      *         // タスクがキャンセルされたとき
      *     } catch {
      *         // その他のエラーが発生したとき
      *     }
      * }
      * // SKKServを停止
      * task.cancel()
      * ```
      */
    /// Converts a reading into candidates, optionally conditioned on left context.
    ///
    /// `leftContext` must already be sanitized (see `sanitizeLeftContext`). It is used for this
    /// call only and never logged.
    public func convert(yomi rawYomi: String, leftContext: String? = nil, inferenceLimit: Int = 1) -> [String] {
        let trimmed = rawYomi.trimmingCharacters(in: .whitespacesAndNewlines)
        // macSKK sends the same request several times while typing; answer repeats from a small
        // cache. The key holds a hash of the context, not the context itself.
        var hasher = Hasher()
        hasher.combine(trimmed)
        hasher.combine(leftContext)
        hasher.combine(inferenceLimit)
        let key = hasher.finalize()
        if cacheSize > 0, let cached = state.cache.first(where: { $0.key == key }) {
            return cached.candidates
        }
        let candidates = convertUncached(trimmed, leftContext: leftContext, inferenceLimit: inferenceLimit)
        if let leftContext, !leftContext.isEmpty {
            let now = ContinuousClock.now
            state.recentWithContext = state.recentWithContext.filter { now - $0.value.time < Self.recentWindow }
            state.recentWithContext[trimmed] = (now, candidates)
        }
        if cacheSize > 0 {
            state.cache.append((key, candidates))
            if state.cache.count > cacheSize { state.cache.removeFirst() }
        }
        return candidates
    }

    static let recentWindow: Duration = .seconds(2)

    /// The result for this reading computed with context within the last 2 seconds, if any.
    /// Used when the app is momentarily busy: macSKK repeats requests for the same reading
    /// while composing, and the one at conversion time is the most likely to hit a busy app.
    func recentContextualResult(yomi rawYomi: String) -> [String]? {
        let trimmed = rawYomi.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let entry = state.recentWithContext[trimmed], ContinuousClock.now - entry.time < Self.recentWindow else { return nil }
        return entry.candidates
    }

    private func convertUncached(_ trimmed: String, leftContext: String?, inferenceLimit: Int) -> [String] {
        if let (stem, okuriKana) = splitOkuri(trimmed) {
            return convertOkuriAri(stem: stem, okuriKana: okuriKana, leftContext: leftContext, inferenceLimit: inferenceLimit)
        }
        let yomi = sanitizeYomi(yomi: trimmed)
        let excludeTexts = readingVariants(yomi)
        return requestCandidates(yomi, leftContext: leftContext, inferenceLimit: inferenceLimit)
            // 読み全文に対応するもの以外・読みと完全一致するもの・読みのカタカナ版と一致するものは除去
            .filter({ result in result.rubyCount == yomi.count && !excludeTexts.contains(result.text) })
            .map({ result in result.text })
    }

    /// 送りあり(`かえr` など)の変換。SKKは語幹+送り仮名の子音しか送ってこないので、
    /// 子音から送り仮名を補った読み(`かえる`)全体を変換し、送り仮名で終わる候補から
    /// 送り仮名を外した語幹(`帰`)を返す。行の確定できない子音はウ段→イ段の順に試す
    /// (`うつくs` は `うつくし` → `美` のように形容詞もイ段で拾える)。
    func convertOkuriAri(stem: String, okuriKana: [String], leftContext: String?, inferenceLimit: Int) -> [String] {
        let excludeTexts = readingVariants(stem)
        var seen = Set<String>()
        var stems: [String] = []
        for kana in okuriKana {
            let yomi = stem + kana
            for result in requestCandidates(yomi, leftContext: leftContext, inferenceLimit: inferenceLimit)
            where result.rubyCount == yomi.count && result.text.hasSuffix(kana) {
                let candidate = String(result.text.dropLast(kana.count))
                if candidate.isEmpty || excludeTexts.contains(candidate) { continue }
                if seen.insert(candidate).inserted { stems.append(candidate) }
            }
        }
        return stems
    }

    private func requestCandidates(_ yomi: String, leftContext: String?, inferenceLimit: Int) -> [Candidate] {
        let option = createConvertOption(weightURL: weightURL, inferenceLimit: inferenceLimit, version: version, leftContext: leftContext)
        // The converter keeps the previous request's Zenzai result and reuses it as a prefix
        // constraint when the same reading arrives again, which would ignore a changed context.
        // Every skkserv request is independent, so start from a clean state.
        converter.stopComposition()
        var composingText = ComposingText()
        composingText.insertAtCursorPosition(yomi, inputStyle: .direct)
        let results = converter.requestCandidates(composingText, options: option).mainResults
        guard let leftContext, !leftContext.isEmpty else { return results }
        return rerank(results, yomi: yomi, leftContext: leftContext)
    }

    /// Reorders the top full-reading candidates by the model's log P(candidate | context, reading).
    /// The converter alone lets context choose only its first candidate.
    private func rerank(_ results: [Candidate], yomi: String, leftContext: String) -> [Candidate] {
        guard rerankCount > 1 else { return results }
        #if canImport(llama)
        let slots = Array(results.indices.filter { results[$0].rubyCount == yomi.count }.prefix(min(rerankCount, ZenzScorer.maxCandidates)))
        guard slots.count > 1 else { return results }
        if state.scorer == nil, !state.scorerFailed {
            state.scorer = ZenzScorer(weightURL: weightURL)
            state.scorerFailed = state.scorer == nil
            if state.scorerFailed { logger.warning("Could not load the model for reranking; using converter order.") }
        }
        guard let scorer = state.scorer,
              let reading = yomi.applyingTransform(.hiraganaToKatakana, reverse: false),
              let scores = scorer.scores(leftContext: leftContext, readingKatakana: reading, candidates: slots.map { results[$0].text })
        else { return results }
        // Stable sort by score; ties keep the converter's order.
        let reordered = zip(slots, scores).enumerated()
            .sorted { a, b in a.element.1 != b.element.1 ? a.element.1 > b.element.1 : a.offset < b.offset }
            .map { results[$0.element.0] }
        var out = results
        for (slot, candidate) in zip(slots, reordered) { out[slot] = candidate }
        return out
        #else
        return results
        #endif
    }

    public func run(host: String = "127.0.0.1", port: Int = 1178, incomingCharset: String.Encoding = .utf8, inferenceLimit: Int = 1, leftContextProvider: LeftContextProvider? = nil, leftContextLength: Int = defaultLeftContextLength) async throws {
        let predictionOption = createConvertOption(weightURL: weightURL, inferenceLimit: inferenceLimit, version: version, requireJapanesePrediction: true)

        // こちらのガイドを参考に実装した。
        // https://swiftonserver.com/using-swiftnio-channels/
        let server = try await ServerBootstrap(group: NIOSingletons.posixEventLoopGroup)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .bind(
                host: host,
                port: port
            ) { channel in
                channel.eventLoop.makeCompletedFuture {
                    return try NIOAsyncChannel(
                        wrappingChannelSynchronously: channel,
                        configuration: NIOAsyncChannel.Configuration(
                            inboundType: ByteBuffer.self,
                            outboundType: ByteBuffer.self
                        )
                    )
                }
            }
        logger.notice("Server started on port \(port) with incoming charset \(incomingCharset.rawValue).")

        try await withThrowingDiscardingTaskGroup { group in
            try await server.executeThenClose { clients in
                for try await client in clients {
                    group.addTask {
                        await handleClient(client: client, host: host, port: port, incomingCharset: incomingCharset, inferenceLimit: inferenceLimit, predictionOption: predictionOption, leftContextProvider: leftContextProvider, leftContextLength: leftContextLength)
                    }
                }
            }
        }
    }

    func handleClient(client: NIOAsyncChannel<ByteBuffer, ByteBuffer>, host: String, port: Int, incomingCharset: String.Encoding, inferenceLimit: Int, predictionOption: ConvertRequestOptions, leftContextProvider: LeftContextProvider?, leftContextLength: Int) async {
        // クライアントが先にソケットを閉じている状態でソケットへの書き込みを行ったりすると例外が発生し、
        // そのあとの接続でinboundMessagesからメッセージが取得できなくなってしまう。
        // それを防ぐため例外をキャッチする必要がある。
        do {
            try await client.executeThenClose { inboundMessages, outbound in
                for try await inboundMessage in inboundMessages {
                    if let bytes = inboundMessage.getBytes(at: 0, length: inboundMessage.readableBytes),
                       let message = String(bytes: bytes, encoding: incomingCharset) {
                        let opcode = message.prefix(1)

                        switch (opcode) {
                        case "0":
                            return
                        case "1":
                            let rawYomi = String(message.suffix(message.count - 1))
                            let yomi = sanitizeYomi(yomi: rawYomi)
                            // Read the context only now, for this request; it is not logged or kept.
                            let candidates: [String]
                            switch leftContextProvider?() ?? .none {
                            case let .text(raw):
                                let leftContext = sanitizeLeftContext(raw, yomi: yomi, maxLength: leftContextLength)
                                candidates = convert(yomi: rawYomi, leftContext: leftContext, inferenceLimit: inferenceLimit)
                            case .none:
                                candidates = convert(yomi: rawYomi, leftContext: nil, inferenceLimit: inferenceLimit)
                            case .unavailable:
                                candidates = recentContextualResult(yomi: rawYomi)
                                    ?? convert(yomi: rawYomi, leftContext: nil, inferenceLimit: inferenceLimit)
                            }
                            let content = candidates.count == 0
                            ? "4\n"
                            : "1/"
                            + candidates.joined(by: "/")
                            + "/\n"
                            try await outbound.write(allocator.buffer(string: content))
                        case "2":
                            try await outbound.write(allocator.buffer(string: "azoo-key-skkserv/" + version + " "))
                        case "3":
                            let hostname = Host.current().localizedName ?? ""
                            try await outbound.write(allocator.buffer(string: "\(hostname)/\(host):\(port) "))
                        case "4":
                            let yomi = sanitizeYomi(yomi: String(message.suffix(message.count - 1)))
                            var composingText = ComposingText()
                            composingText.insertAtCursorPosition(yomi, inputStyle: .direct)
                            let results = converter.requestCandidates(composingText, options: predictionOption)
                            var seen = Set<String>()
                            let candidates = results.mainResults
                                // 読み全文以下の文字長の候補・result.dataが複数の候補は除外
                                .filter({ result in result.data.count == 1 && result.rubyCount > yomi.count })
                                // ひらがなに変換(できないものは除外)
                                .compactMap({ result in result.data.map({ d in d.ruby }).joined().applyingTransform(.hiraganaToKatakana, reverse: true)})
                                // 重複を除去(最初の出現を保持)
                                .filter({ seen.insert($0).inserted })
                            let content = candidates.count == 0
                            ? "4\n"
                            : "1/"
                            + candidates.joined(by: "/")
                            + "/\n"
                            try await outbound.write(allocator.buffer(string: content))
                        default:
                            logger.warning("Unsupported opcode: \(opcode)")
                            break
                        }
                    }
                }
            }
            logger.notice("Connection is closed")
        } catch {
            logger.warning("Hit error: \(error)")
        }
    }
}
