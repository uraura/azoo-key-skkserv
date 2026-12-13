// SPDX-License-Identifier: MIT

#if canImport(llama)
import Foundation
import llama

/// Scores conversion candidates with the zenz-v3 model given left context, so homophones
/// can be reordered by context.
///
/// The converter only lets context pick its first candidate; the rest follow dictionary
/// order. This computes log P(candidate | context, reading) with the zenz-v3 prompt format
/// (`\u{EE02}context\u{EE00}READING\u{EE01}candidate</s>`) for each candidate, reusing the
/// KV cache of the shared prompt.
///
/// Loads its own llama context on the same local weight file (mmap). No network access.
final class ZenzScorer {
    private let model: OpaquePointer
    private let context: OpaquePointer
    private let vocab: OpaquePointer
    private let nVocab: Int
    static let maxCandidates = 16

    init?(weightURL: URL) {
        llama_backend_init()
        var modelParams = llama_model_default_params()
        modelParams.use_mmap = true
        guard let model = llama_model_load_from_file(weightURL.path, modelParams) else { return nil }
        var ctxParams = llama_context_default_params()
        ctxParams.n_ctx = 512
        ctxParams.n_batch = 512
        ctxParams.n_seq_max = UInt32(Self.maxCandidates)
        let threads = Int32(max(1, min(8, ProcessInfo.processInfo.processorCount - 2)))
        ctxParams.n_threads = threads
        ctxParams.n_threads_batch = threads
        guard let context = llama_init_from_model(model, ctxParams),
              let vocab = llama_model_get_vocab(model)
        else {
            llama_model_free(model)
            return nil
        }
        self.model = model
        self.context = context
        self.vocab = vocab
        self.nVocab = Int(llama_vocab_n_tokens(vocab))
    }

    deinit {
        llama_free(context)
        llama_model_free(model)
    }

    /// Log-probability of each candidate (same order). `readingKatakana` is the full reading.
    func scores(leftContext: String, readingKatakana: String, candidates: [String]) -> [Float]? {
        let prompt = preprocess("\u{EE02}" + leftContext + "\u{EE00}" + readingKatakana + "\u{EE01}")
        let promptTokens = tokenize(prompt, addBOS: true)
        guard promptTokens.count >= 1, promptTokens.count < 400 else { return nil }

        // Evaluate the prompt once; each candidate then re-decodes from the last prompt token.
        llama_kv_cache_seq_rm(context, -1, 0, -1)
        if promptTokens.count > 1 {
            guard decode(Array(promptTokens.dropLast()), startPos: 0, logitsFrom: Int.max) else { return nil }
        }
        let base = promptTokens.count - 1
        let candidates = Array(candidates.prefix(Self.maxCandidates))
        // All candidates in one batch: candidate i uses sequence i, sharing the prompt's KV cache.
        for seq in 1..<max(candidates.count, 1) {
            llama_kv_cache_seq_cp(context, 0, llama_seq_id(seq), -1, -1)
        }
        let sequences = candidates.map { [promptTokens[base]] + tokenize(preprocess($0), addBOS: false) + [llama_vocab_eos(vocab)] }
        let total = sequences.reduce(0) { $0 + $1.count }
        guard total <= 512, sequences.allSatisfy({ base + $0.count < 512 }) else { return nil }
        var batch = llama_batch_init(Int32(total), 0, 1)
        defer { llama_batch_free(batch) }
        var starts: [Int] = []
        for (seq, tokens) in sequences.enumerated() {
            starts.append(Int(batch.n_tokens))
            for (i, token) in tokens.enumerated() {
                let n = Int(batch.n_tokens)
                batch.token[n] = token
                batch.pos[n] = llama_pos(base + i)
                batch.n_seq_id[n] = 1
                batch.seq_id[n]![0] = llama_seq_id(seq)
                batch.logits[n] = i < tokens.count - 1 ? 1 : 0
                batch.n_tokens += 1
            }
        }
        guard llama_decode(context, batch) == 0 else { return nil }
        var result: [Float] = []
        for (seq, tokens) in sequences.enumerated() {
            var sum: Float = 0
            // logits at position i predict tokens[i + 1]
            for i in 0..<(tokens.count - 1) {
                guard let logits = llama_get_logits_ith(context, Int32(starts[seq] + i)) else { return nil }
                sum += logSoftmax(logits, token: Int(tokens[i + 1]))
            }
            result.append(sum)
        }
        return result
    }

    private func decode(_ tokens: [llama_token], startPos: Int, logitsFrom: Int) -> Bool {
        var batch = llama_batch_init(Int32(max(tokens.count, 1)), 0, 1)
        defer { llama_batch_free(batch) }
        for (i, token) in tokens.enumerated() {
            let n = Int(batch.n_tokens)
            batch.token[n] = token
            batch.pos[n] = llama_pos(startPos + i)
            batch.n_seq_id[n] = 1
            batch.seq_id[n]![0] = 0
            batch.logits[n] = i >= logitsFrom ? 1 : 0
            batch.n_tokens += 1
        }
        return llama_decode(context, batch) == 0
    }

    private func logSoftmax(_ logits: UnsafeMutablePointer<Float>, token: Int) -> Float {
        var maxLogit = -Float.infinity
        for i in 0..<nVocab { maxLogit = max(maxLogit, logits[i]) }
        var sum: Float = 0
        for i in 0..<nVocab { sum += expf(logits[i] - maxLogit) }
        return logits[token] - maxLogit - logf(sum)
    }

    private func preprocess(_ text: String) -> String {
        // Same as the converter: spaces become ideographic spaces, newlines are dropped.
        text.replacingOccurrences(of: " ", with: "\u{3000}").replacingOccurrences(of: "\n", with: "")
    }

    private func tokenize(_ text: String, addBOS: Bool) -> [llama_token] {
        let utf8Count = text.utf8.count
        let capacity = utf8Count + (addBOS ? 1 : 0) + 1
        var buffer = [llama_token](repeating: 0, count: capacity)
        let n = llama_tokenize(vocab, text, Int32(utf8Count), &buffer, Int32(capacity), addBOS, false)
        return n < 0 ? [] : Array(buffer.prefix(Int(n)))
    }
}
#endif
