import Foundation
import ArgumentParser
import Core
import Logging

LoggingSystem.bootstrap(StreamLogHandler.standardError)
let logger = Logger(label: "io.github.gitusp.azoo-key-skkserv")

let version = "0.4.0"

struct AzooKeySkkserv: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "A SKK server powered by AzooKeyKanaKanjiConverter",
        version: version
    )

    @Option(help: "The network port number to use.")
    var port: Int = 1178

    @Option(help: "The expected incoming character set.")
    var incomingCharset: IncomingCharset = .utf8

    @Option(help: "Maximum number of inferences for AI-based conversion.")
    var inferenceLimit: Int = 3

    @Option(help: ArgumentHelp(
        "Where to get left context for conversion.",
        discussion: "none: no context (default). ax: read up to --context-length characters before the cursor in the focused text field via the macOS Accessibility API, once per conversion request (requires the Accessibility grant; macOS only)."
    ))
    var context: ContextSource = .none

    @Option(help: "Maximum characters of left context passed to the model.")
    var contextLength: Int = defaultLeftContextLength

    @Option(help: ArgumentHelp(
        "Comma-separated bundle identifiers to read context from (allowlist). Other apps get no context.",
        valueName: "bundle-ids"
    ))
    var contextApps: String?

    @Option(help: ArgumentHelp(
        "Comma-separated bundle identifiers never to read context from, in addition to the built-in denylist (password managers, terminals).",
        valueName: "bundle-ids"
    ))
    var contextDenyApps: String?

    @Option(help: "With left context, rescore this many top candidates with the model and reorder them (0 = off).")
    var rerank: Int = 8

    @Flag(help: "Log, per request, which app context was read from and how many characters (or why it was skipped). Never logs the text itself.")
    var logContextStatus = false

    @Option(help: ArgumentHelp("Path to a zenz-v3 GGUF weight to use instead of the bundled one.", valueName: "path"))
    var zenzWeight: String?

    func run() throws {
        Task {
            do {
                try await runServer(context: self)
            } catch let error {
                logger.error("An error occurred: \(error)")
                abort()
            }
        }

        dispatchMain()
    }
}

AzooKeySkkserv.main()

// 文字コードオプション
enum IncomingCharset: String, ExpressibleByArgument, CaseIterable {
    case utf8 = "UTF-8"
    case eucjp = "EUC-JP"

    static var defaultCompletionKind: CompletionKind {
        .list(IncomingCharset.allCases.map { $0.rawValue })
    }

    var stringEncoding: String.Encoding {
        switch self {
            case .utf8: return .utf8
            case .eucjp: return .japaneseEUC
        }
    }
}

// 文脈取得元オプション
enum ContextSource: String, ExpressibleByArgument, CaseIterable {
    case none
    case ax
}

private func bundleIDs(_ list: String?) -> Set<String>? {
    guard let list else { return nil }
    return Set(list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
}

func makeLeftContextProvider(_ options: AzooKeySkkserv) -> LeftContextProvider? {
    switch options.context {
    case .none:
        return nil
    case .ax:
        #if canImport(ApplicationServices) && canImport(AppKit)
        let reader = AXLeftContextReader(
            // Headroom for the inline preedit (▽よみ) that sanitizeLeftContext strips.
            maxLength: options.contextLength + 64,
            allowlist: bundleIDs(options.contextApps),
            denylist: AXLeftContextReader.defaultDenylist.union(bundleIDs(options.contextDenyApps) ?? [])
        )
        if !AXLeftContextReader.isTrusted(prompt: true) {
            logger.warning("Accessibility access is not granted to \(CommandLine.arguments[0]). Conversion runs without context until it is granted in System Settings > Privacy & Security > Accessibility.")
        }
        logger.notice("Left context: ax (allowlist: \(reader.allowlist.map { $0.sorted().joined(separator: ",") } ?? "all apps except denylist")).")
        let logStatus = options.logContextStatus
        let recent = RecentLeftContext()
        return {
            let start = ContinuousClock.now
            let outcome = reader.readWithOutcome()
            let elapsed = ContinuousClock.now - start
            switch outcome {
            case let .text(text, app, pid, path):
                if logStatus { logger.notice("context: \(app): read \(text.count) chars via \(path) in \(elapsed)") }
                recent.store(text, pid: pid)
                return .text(text)
            case let .skipped(reason, app):
                if logStatus { logger.notice("context: \(app ?? "-"): skipped (\(reason)) in \(elapsed)") }
                return .none
            case .busy:
                if let text = recent.take(currentPID: AXLeftContextReader.frontmostWindowOwnerPID()) {
                    if logStatus { logger.notice("context: -: busy, using the read from < 2 s ago (\(text.count) chars) in \(elapsed)") }
                    return .text(text)
                }
                if logStatus { logger.notice("context: -: busy, no recent read in \(elapsed)") }
                return .unavailable
            }
        }
        #else
        logger.warning("--context ax is only supported on macOS; running without context.")
        return nil
        #endif
    }
}

func runServer(context: AzooKeySkkserv) async throws {
    let weightURL = context.zenzWeight.map { URL(fileURLWithPath: $0) }
    let server = await SKKServer(version: version, logger: logger, weightURL: weightURL, rerankCount: context.rerank)
    await server.prepare()
    try await server.run(
        host: "127.0.0.1",
        port: context.port,
        incomingCharset: context.incomingCharset.stringEncoding,
        inferenceLimit: context.inferenceLimit,
        leftContextProvider: makeLeftContextProvider(context),
        leftContextLength: context.contextLength
    )
}
