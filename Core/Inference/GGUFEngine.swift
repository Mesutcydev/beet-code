import Darwin
import Foundation

/// GGUF engine: runs llama.cpp's `llama-server` as a localhost child process
/// against the model's `.gguf` file and streams through the same
/// OpenAI-compatible client used for BYOK servers. This gives Beet Code the
/// full GGUF quantization universe (Q2–Q8, every architecture llama.cpp
/// supports) without vendoring the C++ runtime — llama.cpp already has
/// first-class Apple Silicon Metal support.
///
/// Lifecycle mirrors the MLX engine: admission goes through `MemoryAdvisor`,
/// generation is serialized on the pool's shared `GenerationGate`, and unload
/// terminates the server process.
final class GGUFEngine: LLMEngine, NativeToolConfigurable, SystemPrefixPriming, @unchecked Sendable {

    enum GGUFError: Error, LocalizedError, Equatable {
        case noGGUFFile
        case serverBinaryMissing(String)
        case serverFailedToStart(String)
        case notLoaded
        /// An image turn arrived while the resident server has no multimodal
        /// projector loaded.
        case imageInputUnavailable

        var errorDescription: String? {
            switch self {
            case .noGGUFFile:
                return "No .gguf weight file found in the model directory."
            case .serverBinaryMissing(let hint):
                return hint
            case .serverFailedToStart(let detail):
                return "llama-server failed to start: \(detail)"
            case .notLoaded:
                return "No GGUF model is loaded."
            case .imageInputUnavailable:
                return """
                This model has no vision projector, so it cannot see the attached image. \
                Put the matching mmproj .gguf next to the weights in this model's folder \
                (then reload the model), or remove the image.
                """
            }
        }
    }

    /// Pure decisions — deterministic and unit-testable.
    enum Planner {

        struct DFlashDraft: Sendable, Equatable {
            let repository: String
            let fileName: String
            let sourceURL: URL
            let diskBytes: Int64
            let maxDraftTokens: Int
        }

        struct PerformanceProfile: Sendable, Equatable {
            let batchSize: Int
            let microBatchSize: Int

            /// Measured on the base M4 / 16 GB Qwen3.8 9B Q5 workload:
            /// 193.8 prompt tok/s versus 183.4 at llama.cpp's 2048/512
            /// defaults, while also reducing transient prefill memory.
            static let m4Base16GB = PerformanceProfile(
                batchSize: 1_024,
                microBatchSize: 256)

            static func recommended(for device: DeviceProfile) -> PerformanceProfile? {
                guard device.generationNumber == 4,
                      device.variant == .base,
                      device.memoryGB <= 16
                else { return nil }
                return .m4Base16GB
            }
        }

        enum Speculation: Sendable, Equatable {
            case none
            case mtp
            case dflash(modelPath: String, maxDraftTokens: Int)
            case ngram
            /// PrismML's Metal MTP preset, optionally stacked with ngram-mod.
            case prismMTP(withNGram: Bool)

            var acceleration: EngineAcceleration {
                switch self {
                case .none: .standard
                case .mtp, .prismMTP: .mtp
                case .dflash: .dflash
                case .ngram: .ngram
                }
            }
        }

        /// `general.file_type` of Prism's PQ2_0 packing (Bonsai 2.5 PQ2_0 header).
        static let prismPQ2FileType = 141

        /// PrismML launcher settings for packed Prism weights: its Metal
        /// kernels want flash attention, Bonsai 2.5 samples with min-p 0 (the
        /// GGUF says 0.05), a 2K thinking budget keeps a base-M4 turn bounded,
        /// and 4 context checkpoints cap hybrid-state copies (150 MiB each for
        /// Bonsai 2.5; the default 32 could grow to ~4.8 GB on a 16 GB Mac).
        static let prismTuningArguments = [
            "--flash-attn", "on", "--top-p", "0.95", "--top-k", "20", "--min-p", "0",
            "--reasoning-budget", "2048", "--ctx-checkpoints", "4",
        ]

        /// The fork's "+kernels" Metal switches. Base M4 / 16 GB, PQ2_0 + one
        /// MTP draft: 12.3–13.1 → 14.5 tok/s decode and 33 → 44 tok/s
        /// prefill, byte-identical greedy output; neutral on PTQ1_0.
        static let prismEnvironment = [
            "GGML_METAL_PQ2_COEF": "1",
            "LLAMA_MTP_PREFILL_LEAN": "1",
            "GGML_METAL_SSM_CONV_ROWS": "1",
        ]

        /// Choose the stable speculative path after any explicit DFlash
        /// attempt. ngram-mod is an explicit, reversible preference and must
        /// not be silently shadowed by an embedded MTP head. On Apple
        /// silicon, current llama.cpp Metal builds can spend as much work
        /// evaluating the MTP head as they save by accepting its drafts, so
        /// ordinary decoding remains the stable default there. Other
        /// platforms keep using a model-provided MTP head automatically.
        static func fallbackSpeculation(
            metadata: GGUFMetadata?,
            experimentalNGramEnabled: Bool,
            isAppleSilicon: Bool
        ) -> Speculation {
            // Prism PQ2_0 ships Metal MTP kernels. Base M4 / 16 GB, Bonsai 2.5:
            // MTP alone 15.5 tok/s on fresh text vs 12.2 plain; MTP + ngram-mod
            // 14.8 fresh / 28.5 repeated vs ngram alone 8.3 / 24.2. So the
            // explicit ngram preference rides along instead of replacing MTP.
            // PTQ1_0 lost speed with MTP (9.8 → 7–9) and keeps the paths below.
            if metadata?.fileType == prismPQ2FileType, metadata?.supportsDraftMTP == true {
                return .prismMTP(withNGram: experimentalNGramEnabled)
            }
            if experimentalNGramEnabled { return .ngram }
            if metadata?.supportsDraftMTP == true, !isAppleSilicon { return .mtp }
            return .none
        }

        /// llama.cpp's current OpenAI-compatible request contract maps
        /// `reasoning_effort: none` to a hybrid model's non-thinking chat
        /// template. Chat-only turns use that fast path by default so a tiny
        /// answer cannot spend its entire output allowance in hidden
        /// reasoning. A user can still ask explicitly for deep reasoning;
        /// project-agent turns retain the model's automatic reasoning mode.
        static func reasoningEffort(turns: [ChatTurn], maxTokens: Int?) -> String? {
            if let maxTokens, maxTokens <= 512 { return "none" }
            guard let system = turns.first(where: { $0.role == .system })?.content,
                  system.localizedCaseInsensitiveContains("chat-only mode")
            else { return nil }
            let request = turns.last(where: { $0.role == .user })?.content ?? ""
            return requestsDeepReasoning(request) ? nil : "none"
        }

        /// Same rule as `reasoningEffort`, but the value is fixed for the session.
        /// The effort line is rendered at the top of the prompt, so a per-message
        /// value would invalidate the server's prefix cache. Local chat-only
        /// sessions therefore no longer switch to deep reasoning per message.
        static func pinnedReasoningEffort(turns: [ChatTurn], maxTokens: Int?) -> String? {
            if let maxTokens, maxTokens <= 512 { return "none" }
            guard let system = turns.first(where: { $0.role == .system })?.content,
                  system.localizedCaseInsensitiveContains("chat-only mode")
            else { return nil }
            return "none"
        }

        private static func requestsDeepReasoning(_ request: String) -> Bool {
            let normalized = request.lowercased()
            return [
                "think deeply", "reason carefully", "analyze deeply",
                "step by step", "extended reasoning", "show your reasoning",
                "take your time and think", "work through the proof",
            ].contains(where: normalized.contains)
        }

        /// A multimodal projector is a GGUF too, and its file name is usually
        /// LONGER than the weights it belongs to ("…-mmproj-Q8_0.gguf" beats
        /// "…-PQ2_0.gguf"), so it must be excluded before the longest-name
        /// heuristic runs — otherwise the server is launched on a projector.
        static func isProjectorFile(_ fileName: String) -> Bool {
            let lower = fileName.lowercased()
            guard lower.hasSuffix(".gguf") else { return false }
            return ["mmproj", "mm-proj", "projector", "-clip", "clip-"].contains { lower.contains($0) }
        }

        /// The weight file to serve: the LARGEST `.gguf` in the directory
        /// (multi-file splits are rare; the biggest shard is the real model).
        /// Projectors and LoRA adapters are never weights.
        static func selectGGUF(named fileNames: [String]) -> String? {
            let candidates = fileNames.filter {
                $0.lowercased().hasSuffix(".gguf") && !isProjectorFile($0) && !isLoraFile($0)
            }
            return candidates.max { a, b in
                if a.count != b.count { return a.count < b.count }
                return quantizationLevel(a) < quantizationLevel(b)
            }
        }

        /// A LoRA adapter is also a `.gguf`. llama.cpp builds it into the graph
        /// as extra matmuls (`--lora`), so it must never be served as the base
        /// model — and a model folder may hold several `.gguf` files.
        static func isLoraFile(_ fileName: String) -> Bool {
            let lower = fileName.lowercased()
            guard lower.hasSuffix(".gguf") else { return false }
            // Keep the legacy "abliterate" adapter marker, but match a whole
            // token: "abliterated" names a complete model, not a LoRA.
            let tokens = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            return lower.contains("lora") || tokens.contains("abliterate")
        }

        /// The adapter staged next to the weights, if any. Same ranking idea as
        /// the projector: a name sharing the model's tokens wins.
        static func loraFile(named fileNames: [String], modelID: String? = nil) -> String? {
            let adapters = fileNames.filter(isLoraFile)
            guard !adapters.isEmpty else { return nil }
            let tokens = (modelID ?? "").lowercased()
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .filter { $0.count > 3 }
            func score(_ name: String) -> Int {
                let lower = name.lowercased()
                var value = 0
                if !tokens.isEmpty, tokens.contains(where: { lower.contains($0) }) { value += 4 }
                if lower.contains("lora") { value += 2 }
                return value
            }
            return adapters.max { score($0) < score($1) }
        }

        /// The multimodal projector staged next to the weights, if any.
        /// Ranking prefers a projector whose name shares the model's own
        /// tokens (several models can live in one imported folder), then the
        /// Q8_0 shipping pack over the BF16 reference.
        static func projectorFile(named fileNames: [String], modelID: String? = nil) -> String? {
            let projectors = fileNames.filter(isProjectorFile)
            guard !projectors.isEmpty else { return nil }
            let tokens = (modelID ?? "").lowercased()
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .filter { $0.count > 3 }
            func score(_ name: String) -> Int {
                let lower = name.lowercased()
                var value = 0
                if !tokens.isEmpty, tokens.contains(where: { lower.contains($0) }) { value += 4 }
                if lower.contains("q8") { value += 2 }
                if lower.contains("bf16") || lower.contains("f16") || lower.contains("fp16") { value += 1 }
                return value
            }
            return projectors.max { score($0) < score($1) }
        }

        /// Numeric -q<digits> marker ("model-q8.gguf" -> 8); 0 when absent.
        private static func quantizationLevel(_ name: String) -> Int {
            let lower = name.lowercased()
            guard let dot = lower.range(of: ".gguf") else { return 0 }
            let stem = String(lower[lower.startIndex..<dot.lowerBound])
            guard let qRange = stem.range(of: "-q") else { return 0 }
            let rest = stem[qRange.upperBound...]
            let digits = rest.prefix(while: { $0.isNumber })
            guard digits.count > 0 else { return 0 }
            return Int(digits) ?? 0
        }

        /// Server launch arguments: loopback-only, no web UI, GPU-offloaded.
        /// Speculation is explicit and mutually exclusive. DFlash takes a
        /// separate 4-bit draft checkpoint; MTP uses next-token tensors
        /// embedded in the target GGUF. The ordinary launch remains the
        /// default and contains no experimental flags. `mmprojPath` is added
        /// only when the model folder actually ships a projector — a text-only
        /// launch must never pay for (or fail on) a vision tower.
        static func serverArguments(modelPath: String, port: Int, contextSize: Int = defaultContextSize,
                                    speculation: Speculation = .none,
                                    performanceProfile: PerformanceProfile? = nil,
                                    mmprojPath: String? = nil,
                                    loraPath: String? = nil,
                                    loraScale: Double = 1.0,
                                    cpuPle: Bool = false) -> [String] {
            var args = [
                "--model", modelPath,
                "--host", "127.0.0.1",
                "--port", String(port),
                "--ctx-size", String(clampContextSize(contextSize)),
                // Beet Code serializes generation for one local user. One
                // slot avoids reserving four independent KV contexts while
                // keeping the full requested context available to the chat.
                "--parallel", "1",
                // Full conversation replay has a stable prefix. Make the
                // server's exact-prefix KV reuse contract explicit.
                "--cache-prompt",
                // llama.cpp's Jinja chat templates are the path that accepts
                // OpenAI-compatible native tool definitions for Qwen/Llama.
                // The request layer still retries without tools when an older
                // embedded server rejects them.
                "--jinja",
            ]
            if cpuPle {
                // SSD-backed PLE launch (SSDBacking): CPU-only
                // decoding with the whole file memory-mapped and the
                // per-layer-embedding ("Engram") table read from disk row by
                // row on demand. No warmup — it would page the entire table
                // in and defeat the whole point.
                args += [
                    "--n-gpu-layers", "0",
                    "--load-mode", "mmap",
                    "--lazy-mode", "on",
                    "--no-warmup",
                ]
            } else {
                args += ["--n-gpu-layers", "99"]
            }
            args += [
                "--alias", "beetcode",
                "--no-webui",
            ]
            if let mmprojPath, !mmprojPath.isEmpty {
                // Multimodal projector: image input only. Explicit and
                // eager-disabled — the vision tower must not auto-resolve
                // some other file, and text-only turns must stay exact.
                args += ["--mmproj", mmprojPath]
            }
            if let loraPath, !loraPath.isEmpty, loraScale > 0 {
                // Adapter staged beside the weights. llama.cpp builds a LoRA
                // into the graph as extra matmuls instead of merging it, so
                // the published weights stay byte-identical and the scale is a
                // live knob (`loraScale == 0` means the adapter is not loaded
                // at all).
                args += ["--lora-scaled", "\(loraPath):\(loraScaleArgument(loraScale))"]
            }
            if let performanceProfile {
                args += [
                    "--batch-size", String(performanceProfile.batchSize),
                    "--ubatch-size", String(performanceProfile.microBatchSize),
                ]
            }
            switch speculation {
            case .none:
                break
            case .mtp:
                // Deeper MTP drafts lose acceptance quickly for code.
                args += ["--spec-type", "draft-mtp", "--spec-draft-n-max", "2"]
            case .dflash(let draftPath, let maxDraftTokens):
                args += [
                    "--spec-draft-model", draftPath,
                    "--spec-type", "draft-dflash",
                    "--spec-draft-n-max", String(maxDraftTokens),
                    "--flash-attn", "on",
                ]
            case .ngram:
                // Model-free and constant-memory (~16 MB). Upstream defaults
                // deliberately require long matches to protect quality.
                args += ["--spec-type", "ngram-mod"]
            case .prismMTP(let withNGram):
                // PrismML's Metal preset: one draft, kept only when confident.
                // ngram-mod keeps its own 48–64 token drafts alongside.
                args += ["--spec-type", withNGram ? "draft-mtp,ngram-mod" : "draft-mtp",
                         "--spec-draft-n-min", "0", "--spec-draft-n-max", "1",
                         "--spec-draft-p-min", "0.6"]
            }
            return args
        }

        /// llama.cpp parses `FILE:SCALE`. Plain `%g` keeps "1" rather than
        /// "1.000000" so a launch line stays readable in logs.
        static func loraScaleArgument(_ scale: Double) -> String {
            String(format: "%g", scale)
        }

        /// The first experimental pairing is intentionally narrow. The
        /// draft was trained for Qwen3.5 9B; using it with a different size
        /// can make speculation slower or invalid. Imported derivatives are
        /// accepted only when the GGUF id/name still identifies both family
        /// and parameter size.
        static func dflashDraft(modelID: String, metadata: GGUFMetadata?) -> DFlashDraft? {
            let identity = [modelID, metadata?.modelName, metadata?.architecture]
                .compactMap { $0 }
                .joined(separator: " ")
                .lowercased()
                .filter { $0.isLetter || $0.isNumber }
            guard identity.contains("qwen35"), identity.contains("9b") else { return nil }
            let repository = "Anbeeld/Qwen3.5-9B-DFlash-GGUF"
            let fileName = "qwen35-9b-dflash-Q4_K_M.gguf"
            return DFlashDraft(
                repository: repository,
                fileName: fileName,
                sourceURL: URL(
                    string: "https://huggingface.co/\(repository)/resolve/main/\(fileName)")!,
                diskBytes: 765_959_872,
                // Quantized verification widths above five currently lose
                // efficiency on Apple silicon; four is the conservative
                // coding/agent default.
                maxDraftTokens: 4)
        }

        /// Context the server gets when the catalog says nothing.
        static let defaultContextSize = 8_192
        /// Sanity ceiling for any launch. The RAM-aware choice below is the
        /// real limit; this only bounds absurd catalog values (attention cost
        /// also grows quadratically past a few hundred K).
        static let maxContextSize = 262_144
        static let minContextSize = 4_096
        /// Conservative cap when the GGUF header can't be sniffed: KV cache
        /// scales linearly with ctx and MemoryAdvisor admission counts only
        /// the weights, so unknown models stay in proven-safe territory.
        static let fallbackContextSize = 32_768
        /// SSD-backed (PLE) launches keep a modest KV budget: the resident
        /// weights already sit near the top of the dedicated budget, and the
        /// 22 KiB/token hybrid KV is cheap — a hard cap keeps the whole plan
        /// predictable on a paging-heavy path.
        static let ssdContextCap = 8_192

        static func clampContextSize(_ requested: Int) -> Int {
            min(max(requested, minContextSize), maxContextSize)
        }

        /// KV cache bytes per token (f16 K+V): 2 caches × layers × kv-heads ×
        /// head-dim × 2 bytes. Needs the transformer dims from the GGUF
        /// header; MHA models (no kv-head count) use the full head count.
        /// Hybrid models only cache every `full_attention_interval`th layer
        /// (rounded up, so an MTP layer is counted too); explicit key/value
        /// lengths beat embedding / heads. Bonsai 2.5: ~68 KiB/token, not
        /// the ~216 KiB the dense formula gave, so a base M4 gets ~24K
        /// context instead of ~6K.
        static func kvBytesPerToken(metadata: GGUFMetadata) -> Int? {
            guard let blocks = metadata.blockCount,
                  let embedding = metadata.embeddingLength,
                  let heads = metadata.attentionHeadCount, heads > 0
            else { return nil }
            let kvHeads = metadata.attentionHeadCountKV ?? heads
            let keyDim = metadata.attentionKeyLength ?? embedding / heads
            let valueDim = metadata.attentionValueLength ?? keyDim
            let interval = max(metadata.fullAttentionInterval ?? 1, 1)
            let layers = (blocks + interval - 1) / interval
            guard kvHeads > 0, keyDim > 0, valueDim > 0 else { return nil }
            let (value, overflow) = (layers * kvHeads).multipliedReportingOverflow(by: (keyDim + valueDim) * 2)
            return overflow ? nil : value
        }

        /// Largest context that fits the RAM budget honestly: the weights'
        /// projected footprint is spent first, what remains buys KV tokens.
        /// `availableBudget` is MemoryAdvisor's usable-minus-footprint figure.
        /// The floor is `minContextSize` — the load was already admitted on
        /// the weights, and 4 K of KV is small next to any 9 B file.
        static func chooseContextSize(
            requested: Int,
            kvBytesPerToken: Int?,
            projectedWeights: UInt64,
            availableBudget: UInt64
        ) -> Int {
            let requestedClamped = clampContextSize(requested)
            guard let kvPerToken = kvBytesPerToken, kvPerToken > 0 else {
                return min(requestedClamped, fallbackContextSize)
            }
            let kvBudget = availableBudget > projectedWeights ? availableBudget - projectedWeights : 0
            let affordable = kvBudget / UInt64(kvPerToken)
            let capped = min(UInt64(requestedClamped), affordable)
            return max(Int(capped), minContextSize)
        }

        /// Watchdog script: kill the server when the APP dies, even on a
        /// hard crash (SIGABRT skips applicationWillTerminate). macOS has no
        /// parent-death signal, so a tiny /bin/sh loop polls both PIDs; it
        /// exits as soon as either is gone, killing the server if the parent
        /// went first. Pure function for tests.
        static func janitorCommand(serverPID: Int32, parentPID: Int32) -> [String] {
            [
                "-c",
                """
                while kill -0 "$1" 2>/dev/null; do
                  kill -0 "$2" 2>/dev/null || { kill "$1" 2>/dev/null; break; }
                  sleep 3
                done
                """,
                "beetcode-gguf-janitor", String(serverPID), String(parentPID),
            ]
        }

        /// True when the health response body indicates the model is ready.
        static func isHealthy(responseBody: String) -> Bool {
            responseBody.contains("\"data\"") || responseBody.contains("beetcode")
        }
    }

    // MARK: State

    private let lock = NSLock()
    private var process: Process?
    /// Crash-safety watchdog for `process` (see Planner.janitorCommand).
    private var janitor: Process?
    private var port: Int = 0
    private var loadedID: String?
    /// The ctx-size the running server was actually launched with (RAM-fitted
    /// by the Planner — often smaller than the catalog window). The agent
    /// loop compacts against this, never the catalog number.
    private var launchedContextSize: Int?
    private var statsState = EngineStats()
    /// The active HTTP relay task. Retaining it makes Stop cancel the request
    /// instead of waiting for llama-server to finish the full response.
    private var generationTask: Task<Void, Never>?
    private var mediaTask: Task<OmniMediaResult, Error>?
    private var mediaID: UUID?
    private var generationID: UUID?
    /// Compact task-specific catalog supplied by AgentLoop. llama-server can
    /// apply the model's native tool template instead of relying only on the
    /// text fence described in the system prompt.
    private var nativeTools: [NativeToolSpec] = []
    /// Stateless replay buffer — identical semantics to RemoteLLMEngine:
    /// llama-server slots are not guaranteed across requests, so every call
    /// sends the full conversation.
    private var accumulated: [ChatTurn] = []
    /// Runtime truth: this resident server was launched with a multimodal
    /// projector, so it can accept image content parts. Cleared on unload.
    private var hasProjector = false
    /// Absolute path of the projector the resident server was launched with.
    private var projectorPath: String?
    /// Absolute path of the LoRA adapter the resident server was launched with.
    private var appliedLoraPath: String?

    private let experimentalDFlashEnabled: Bool
    private let experimentalNGramEnabled: Bool
    /// Strength for a LoRA adapter staged beside the weights. 0 disables the
    /// adapter without deleting it.
    private let loraScale: Double
    private let preferredRuntime: ManagedInferenceRuntime?
    private let resolveCompatibilityRuntime: @Sendable (String, String?, Int?) -> ManagedInferenceRuntime?

    init(
        experimentalDFlashEnabled: Bool = false,
        experimentalNGramEnabled: Bool = false,
        loraScale: Double = 1.0,
        preferredRuntime: ManagedInferenceRuntime? = nil,
        resolveCompatibilityRuntime: @escaping @Sendable (String, String?, Int?) -> ManagedInferenceRuntime? = {
            ManagedInferenceRuntime.resolveGGUFCompatibility(modelID: $0, architecture: $1, fileType: $2)
        }
    ) {
        self.experimentalDFlashEnabled = experimentalDFlashEnabled
        self.experimentalNGramEnabled = experimentalNGramEnabled
        self.loraScale = loraScale
        self.preferredRuntime = preferredRuntime
        self.resolveCompatibilityRuntime = resolveCompatibilityRuntime
    }

    var loadedModelID: String? {
        get async { withLock { loadedID } }
    }

    var effectiveContextWindow: Int? {
        get async { withLock { launchedContextSize } }
    }

    var stats: EngineStats {
        get async { withLock { statsState } }
    }

    var externalResidentMemoryBytes: UInt64? {
        get async {
            let pid = withLock { process?.processIdentifier }
            guard let pid else { return nil }
            return MemoryAdvisor.processFootprint(pid: pid)
        }
    }

    func configureNativeTools(_ tools: [NativeToolSpec]) {
        withLock { nativeTools = tools }
    }

    // MARK: Lifecycle

    func load(directory: URL, modelID: String, diskBytes: Int64) async throws {
        try await load(directory: directory, modelID: modelID, diskBytes: diskBytes, contextSize: nil)
    }

    /// `contextSize` comes from the catalog entry; the Planner fits it to the
    /// RAM budget (KV cache) before launch. nil uses the 8 K default.
    func load(directory: URL, modelID: String, diskBytes: Int64, contextSize: Int?) async throws {
        try await load(
            directory: directory, modelID: modelID, diskBytes: diskBytes,
            contextSize: contextSize, ssdBacking: nil)
    }

    /// SSD-backed (PLE) load: `ssdBacking` comes from the pool's sniff (or is
    /// re-derived here from the GGUF header) and switches the launch to
    /// CPU-only mmap with `--lazy-mode on`, admitting against the RESIDENT
    /// projection instead of the whole file.
    func load(
        directory: URL, modelID: String, diskBytes: Int64, contextSize: Int?,
        ssdBacking: SSDBacking?
    ) async throws {
        // Defensive: loading while resident must replace the old server, not
        // orphan it (the pool normally prevents this; the unpooled path and
        // tests don't).
        if withLock({ process != nil }) {
            await unload()
        }

        let fileNames = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        guard let ggufName = Planner.selectGGUF(named: fileNames) else {
            throw GGUFError.noGGUFFile
        }
        let modelPath = directory.appendingPathComponent(ggufName).path
        // Vision: a projector staged beside the weights turns this server into
        // a multimodal one. Absent → image turns are refused with an explicit
        // error instead of being silently dropped, and the caller keeps its
        // described-image fallback.
        let mmprojPath = Planner.projectorFile(named: fileNames, modelID: modelID)
            .map { directory.appendingPathComponent($0).path }
        // A LoRA adapter staged beside the weights is built into the graph by
        // llama.cpp at load time, never merged into them — so an ablation
        // adapter rides on the published pack. Scale 0 keeps it on disk but
        // unloaded, which is the A/B switch.
        let loraPath = loraScale > 0
            ? Planner.loraFile(named: fileNames, modelID: modelID)
                .map { directory.appendingPathComponent($0).path }
            : nil
        let sniffed = GGUFMetadata.read(from: URL(fileURLWithPath: modelPath))
        // Same admission authority as every other engine — resolved AFTER the
        // header sniff so a PLE-declaring GGUF admits against its resident
        // projection (file minus the SSD-paged table) rather than the file.
        let resolvedSSD = ssdBacking ?? Self.ssdBackingFromMetadata(sniffed, diskBytes: diskBytes)
        try MemoryAdvisor.admitLoad(diskBytes: diskBytes, format: .gguf, ssdBacking: resolvedSSD)
        if resolvedSSD != nil {
            Log.engine.info("SSD-backed (PLE) load for \(modelID, privacy: .public): resident \(resolvedSSD!.residentBytes) of \(diskBytes) bytes")
        }
        // Compatibility rules are independent of opt-in acceleration and
        // apply to imported checkpoints as well as the built-in catalog.
        let updatedRuntime = preferredRuntime
            ?? resolveCompatibilityRuntime(modelID, sniffed?.architecture, sniffed?.fileType)
            ?? ManagedInferenceRuntime.resolve(kind: .llamaMetal, modelID: modelID)
        let updatedBinary = updatedRuntime?.executableURL()
        let packedPrism = [141, 142, 143].contains(sniffed?.fileType ?? -1)
        if packedPrism && updatedBinary == nil {
            throw GGUFError.serverBinaryMissing("This packed Bonsai model requires the Prism runtime. Run scripts/install-inference-runtimes.py --runtime compatible, then reload it.")
        }
        let stableBinary = try? Self.resolveServerBinary()
        guard let binary = updatedBinary ?? stableBinary else {
            throw GGUFError.serverBinaryMissing(
                "llama-server not found. Install a compatible runtime or llama.cpp to run GGUF models.")
        }
        // An SSD-backed launch is pointless (and memory-hazardous) against a
        // runtime that rejects `--lazy-mode`: fail fast with install guidance
        // instead of a health-timeout.
        if resolvedSSD != nil, !(await Self.binarySupportsLazyMode(binary)) {
            throw GGUFError.serverBinaryMissing(
                "This SSD-backed (PLE) model needs a llama-server with --lazy-mode support. "
                    + "Install the PLE-compatible runtime and reload the model.")
        }
        let candidateDraft = experimentalDFlashEnabled && resolvedSSD == nil
            ? Planner.dflashDraft(modelID: modelID, metadata: sniffed)
            : nil
        let dflashDraft: Planner.DFlashDraft?
        if let candidateDraft,
           (try? MemoryAdvisor.admitLoad(
                diskBytes: diskBytes + candidateDraft.diskBytes,
                format: .gguf)) != nil {
            dflashDraft = candidateDraft
        } else {
            dflashDraft = nil
            if candidateDraft != nil {
                Log.engine.warning(
                    "DFlash skipped: target plus draft exceeds the current safe memory budget")
            }
        }
        let reservedDraftBytes = dflashDraft.map {
            MemoryAdvisor.projectedFootprint(diskBytes: $0.diskBytes, format: .gguf)
        } ?? 0
        // SSD-backed launches plan KV against the dedicated SSD budget and a
        // hard context cap; the normal path keeps its proven budget math.
        let contextBudget: UInt64
        let projectedWeightsForContext: UInt64
        if let resolvedSSD {
            contextBudget = max(
                MemoryAdvisor.usableBudgetSsdBacked() - reservedDraftBytes, 0)
            projectedWeightsForContext = MemoryAdvisor.projectedFootprint(
                diskBytes: diskBytes, format: .gguf, ssdBacking: resolvedSSD)
        } else {
            contextBudget = MemoryAdvisor.availableBudget > reservedDraftBytes
                ? MemoryAdvisor.availableBudget - reservedDraftBytes
                : 0
            projectedWeightsForContext = MemoryAdvisor.projectedFootprint(
                diskBytes: diskBytes,
                format: .gguf)
        }
        let requestedContext = resolvedSSD != nil
            ? min(contextSize ?? Planner.defaultContextSize, Planner.ssdContextCap)
            : (contextSize ?? Planner.defaultContextSize)
        let chosenContext = Planner.chooseContextSize(
            requested: requestedContext,
            kvBytesPerToken: sniffed.flatMap(Planner.kvBytesPerToken),
            projectedWeights: projectedWeightsForContext,
            availableBudget: contextBudget)

        // Experimental DFlash gets the first attempt only for the exact
        // compatible family/size and when its additional working set fits.
        // It may download the public 4-bit draft on first use, hence the
        // longer health timeout. Any failure falls back to existing MTP and
        // finally ordinary decoding, so enabling the experiment cannot make
        // a previously working GGUF model unloadable.
        // SSD-backed launches never speculate: every draft model is extra
        // resident weight on a path that is already at its budget's edge.
        let fallbackSpeculation = resolvedSSD != nil
            ? Planner.Speculation.none
            : Planner.fallbackSpeculation(
                metadata: sniffed,
                experimentalNGramEnabled: experimentalNGramEnabled,
                isAppleSilicon: DeviceProfile.current().isAppleSilicon)
        var usedSpeculation: Planner.Speculation = .none
        var attempt: (child: Process, watchdog: Process, port: Int)?
        if let dflashDraft {
            do {
                let draftPath = try await Self.cachedDFlashDraftPath(for: dflashDraft)
                let mode = Planner.Speculation.dflash(
                    modelPath: draftPath,
                    maxDraftTokens: dflashDraft.maxDraftTokens)
                attempt = try await launchServer(
                    binary: binary, modelPath: modelPath,
                    contextSize: chosenContext, speculation: mode,
                    mmprojPath: mmprojPath,
                    loraPath: loraPath,
                    timeout: 180, cpuPle: resolvedSSD != nil)
                if attempt != nil {
                    usedSpeculation = mode
                } else {
                    Log.engine.warning(
                        "DFlash launch failed; retrying with a stable decoding path")
                }
            } catch {
                Log.engine.warning(
                    "DFlash draft unavailable (\(error.localizedDescription, privacy: .public)); retrying with a stable decoding path")
            }
        }
        if attempt == nil, fallbackSpeculation != .none {
            let mode = fallbackSpeculation
            attempt = try await launchServer(
                binary: binary, modelPath: modelPath,
                contextSize: chosenContext, speculation: mode,
                mmprojPath: mmprojPath,
                loraPath: loraPath, cpuPle: resolvedSSD != nil)
            if attempt != nil {
                usedSpeculation = mode
            } else {
                Log.engine.warning(
                    "llama-server rejected the selected acceleration; retrying standard decoding")
            }
        }
        if attempt == nil {
            usedSpeculation = .none
            attempt = try await launchServer(
                binary: binary, modelPath: modelPath,
                contextSize: chosenContext, speculation: .none,
                mmprojPath: mmprojPath,
                loraPath: loraPath, cpuPle: resolvedSSD != nil)
        }
        var usedUpdatedRuntime = updatedBinary != nil && binary == updatedBinary
        if attempt == nil, !packedPrism, usedUpdatedRuntime, let stableBinary, stableBinary != binary {
            Log.engine.warning("Model-specific runtime could not load this checkpoint; retrying the existing GGUF runtime")
            usedUpdatedRuntime = false
            usedSpeculation = .none
            attempt = try await launchServer(
                binary: stableBinary, modelPath: modelPath,
                contextSize: chosenContext, speculation: .none,
                mmprojPath: mmprojPath, loraPath: loraPath,
                cpuPle: resolvedSSD != nil)
        }
        guard let (child, watchdog, serverPort) = attempt else {
            throw GGUFError.serverFailedToStart(
                "no response from llama-server after experimental and stable launch attempts")
        }

        withLock {
            self.process = child
            self.janitor = watchdog
            self.port = serverPort
            self.loadedID = modelID
            self.launchedContextSize = chosenContext
            self.statsState = EngineStats(acceleration: usedSpeculation.acceleration)
            self.statsState.runtimeName = resolvedSSD != nil
                ? "llama.cpp CPU·PLE"
                : (usedUpdatedRuntime ? "llama.cpp Metal" : nil)
            self.hasProjector = mmprojPath != nil
            self.projectorPath = mmprojPath
            self.appliedLoraPath = loraPath
            self.accumulated.removeAll()
        }
        child.terminationHandler = { [weak self] _ in
            ChildProcessRegistry.unregister(child)
            guard let self else { return }
            self.withLock {
                self.process = nil
                self.loadedID = nil
            }
        }
        Log.engine.info("GGUF server ready: \(modelID, privacy: .public) on port \(serverPort)")
    }

    func unload() async {
        withLock { mediaTask?.cancel(); mediaTask = nil; mediaID = nil }
        let (child, watchdog, generation) = withLock { () -> (Process?, Process?, Task<Void, Never>?) in
            let p = process
            let j = janitor
            let generation = generationTask
            process = nil
            janitor = nil
            generationTask = nil
            generationID = nil
            port = 0
            loadedID = nil
            launchedContextSize = nil
            statsState = EngineStats()
            hasProjector = false
            projectorPath = nil
            appliedLoraPath = nil
            accumulated.removeAll()
            return (p, j, generation)
        }
        generation?.cancel()
        // The watchdog exits on its own once the server is gone; terminate it
        // explicitly so unload never waits on its 3 s poll.
        if let watchdog, watchdog.isRunning { watchdog.terminate() }
        guard let child, child.isRunning else { return }
        child.terminate()
        // Graceful → forced: never leak a model server.
        let deadline = Date().addingTimeInterval(3)
        while child.isRunning && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if child.isRunning {
            kill(child.processIdentifier, SIGKILL)
        }
    }

    func reset() async {
        withLock { accumulated.removeAll() }
    }

    func rebaseConversation(to turns: [ChatTurn]) async -> SemanticRebaseResult {
        let preserved = withLock { () -> Int in
            let count = SemanticContextPlanner.commonPrefixTurnCount(
                accumulated, turns)
            accumulated = turns
            return count
        }
        // Deliberately do not reset or restart llama-server. Its single slot
        // retains token-granular KV pages, and --cache-prompt reuses the exact
        // prefix through the last unchanged semantic turn.
        return SemanticRebaseResult(
            installedHistory: true,
            preservedCachePrefixTurns: preserved)
    }

    // MARK: System prefix priming

    /// Fills the server's prompt cache with the session's stable head (tool
    /// block, reasoning line, system prompt), so the first real turn only
    /// prefills the user's message. Generates one token, discards it, and
    /// leaves `accumulated` alone. Best effort: a failure only means the first
    /// turn pays the prefill itself.
    func primeSystemPrefix(_ system: String, maxTokens: Int?) async {
        guard withLock({ loadedID != nil }) else { return }
        let turns = [ChatTurn(role: .system, content: system)]
        let baseURL = withLock { URL(string: "http://127.0.0.1:\(port)/v1")! }
        let tools = withLock { nativeTools }
        let stream = RemoteLLMClient.streamOpenAICompatible(
            provider: .custom,
            baseURL: baseURL,
            apiKey: "",
            model: "beetcode",
            turns: turns,
            temperature: 0,
            maxTokens: 1,
            // Use the effort the real turns send (derived from their token
            // budget, not from this one-token request), or the template renders
            // differently and the cached prefix misses.
            reasoningEffort: Planner.pinnedReasoningEffort(turns: turns, maxTokens: maxTokens),
            cachePrompt: true,
            tools: tools,
            slowPrefill: true,
            onUsage: { _ in })
        do {
            for try await _ in stream {}
        } catch {
            // Best effort, see the doc comment.
        }
    }

    // MARK: Generation

    func stream(

        adding turns: [ChatTurn],
        maxTokens: Int?,
        temperature: Double?
    ) -> AsyncThrowingStream<String, Error> {
        // An image turn on a server with no projector must fail loudly: a model
        // that cannot see would otherwise answer about a picture it never
        // received, and the user would believe it looked.
        let carriesImages = turns.contains { !$0.images.isEmpty }
        if carriesImages, !withLock({ hasProjector }) {
            return AsyncThrowingStream { continuation in
                continuation.finish(throwing: GGUFError.imageInputUnavailable)
            }
        }
        let allTurns = withLock { () -> [ChatTurn] in
            accumulated.append(contentsOf: turns)
            return accumulated
        }
        let baseURL = withLock { URL(string: "http://127.0.0.1:\(port)/v1")! }
        let usageBox = UsageBox()
        let tools = withLock { nativeTools }
        let onUsage: @Sendable (RemoteLLMClient.UsageInfo) -> Void = { [weak self] usage in
            usageBox.store(usage)
            self?.noteUsage(usage, startedAt: usageBox.started)
        }
        let inner = RemoteLLMClient.streamOpenAICompatible(
            provider: .custom,
            baseURL: baseURL,
            apiKey: "",
            model: "beetcode",
            turns: allTurns,
            temperature: temperature ?? 0.6,
            maxTokens: maxTokens,
            reasoningEffort: Planner.pinnedReasoningEffort(
                turns: allTurns, maxTokens: maxTokens),
            cachePrompt: true,
            tools: tools,
            // A cold prefill of a large prompt is silent for minutes on this Mac.
            slowPrefill: true,
            onUsage: onUsage)

        // Relay while measuring throughput (same stats contract as the other
        // engines).
        return AsyncThrowingStream { continuation in
            let id = UUID()
            let task = Task { [weak self] in
                defer { self?.clearGenerationTask(id: id) }
                var tokens = 0
                let started = Date()
                do {
                    for try await chunk in inner {
                        if Task.isCancelled { break }
                        continuation.yield(chunk)
                        tokens += 1
                    }
                    let elapsed = Date().timeIntervalSince(started)
                    if elapsed > 0.2, usageBox.load() == nil {
                        // NSLock lives inside the synchronous withLock
                        // helper — never raw lock/unlock in async contexts.
                        if let self {
                            self.withLock {
                                let nextSerial = self.statsState.usageSerial + 1
                                let runtimeName = self.statsState.runtimeName
                                self.statsState = EngineStats(
                                    tokensPerSecond: Double(tokens) / elapsed,
                                    generatedTokens: tokens,
                                    usageSerial: nextSerial,
                                    acceleration: self.statsState.acceleration)
                                self.statsState.runtimeName = runtimeName
                            }
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            setGenerationTask(task, id: id)
            continuation.onTermination = { _ in
                task.cancel()
                self.clearGenerationTask(id: id)
            }
        }
    }

    func streamReplay(_ turns: [ChatTurn], maxTokens: Int?, temperature: Double?) -> AsyncThrowingStream<String, Error> {
        IsolatedTranscriptReplay.stream(
            turns,
            maxTokens: maxTokens,
            temperature: temperature,
            swapOut: {
                self.withLock {
                    let old = self.accumulated
                    self.accumulated = []
                    return old
                }
            },
            swapIn: { saved in self.withLock { self.accumulated = saved } },
            generate: { self.stream(adding: $0, maxTokens: $1, temperature: $2) })
    }

    func processMedia(_ request: OmniMediaRequest) async throws -> OmniMediaResult {
        let endpoint = withLock { port > 0 && loadedID != nil ? port : nil }
        guard let endpoint else {
            throw LocalOmniClient.Failure.unavailable("Load a local Omni GGUF model with its matching vision/audio projector first.")
        }
        let client = LocalOmniClient(baseURL: URL(string: "http://127.0.0.1:\(endpoint)")!)
        let id = UUID()
        let task = Task { try await client.perform(request) }
        withLock { mediaTask?.cancel(); mediaTask = task; mediaID = id }
        defer { withLock { if mediaID == id { mediaTask = nil; mediaID = nil } } }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }

    func cancelGeneration() async {
        let task = withLock { generationTask }
        task?.cancel()
        withLock { mediaTask?.cancel() }
    }

    /// True when the resident server was launched with a multimodal projector
    /// and can therefore decode image content parts.
    var supportsImageInput: Bool {
        get async { withLock { hasProjector } }
    }

    /// Path of the projector the resident server is using, for diagnostics.
    var loadedProjectorPath: String? {
        get async { withLock { projectorPath } }
    }

    /// Path of the LoRA adapter the resident server is using, for diagnostics.
    var loadedLoraPath: String? {
        get async { withLock { appliedLoraPath } }
    }

    /// llama-server supplies exact usage in its final SSE frame. Prefer that
    /// over transport-chunk counting so the status bar and per-answer token
    /// details remain truthful even when the network coalesces many tokens
    /// into one chunk.
    private func noteUsage(
        _ usage: RemoteLLMClient.UsageInfo,
        startedAt: Date
    ) {
        let completion = usage.completionTokens ?? 0
        let prompt = usage.promptTokens ?? 0
        guard completion > 0 || prompt > 0 else { return }
        let elapsed = Date().timeIntervalSince(startedAt)
        withLock {
            let nextSerial = statsState.usageSerial + 1
            let runtimeName = statsState.runtimeName
            statsState = EngineStats(
                tokensPerSecond: usage.tokensPerSecond
                    ?? (elapsed > 0 && completion > 0
                        ? Double(completion) / elapsed
                        : nil),
                generatedTokens: completion,
                promptTokens: prompt,
                usageSerial: nextSerial,
                acceleration: statsState.acceleration)
            statsState.runtimeName = runtimeName
        }
    }

    private final class UsageBox: @unchecked Sendable {
        let started = Date()
        private let lock = NSLock()
        private var last: RemoteLLMClient.UsageInfo?

        func store(_ usage: RemoteLLMClient.UsageInfo) {
            lock.lock()
            last = usage
            lock.unlock()
        }

        func load() -> RemoteLLMClient.UsageInfo? {
            lock.lock()
            defer { lock.unlock() }
            return last
        }
    }

    private func setGenerationTask(_ task: Task<Void, Never>, id: UUID) {
        withLock {
            generationTask = task
            generationID = id
        }
    }

    private func clearGenerationTask(id: UUID) {
        withLock {
            if generationID == id {
                generationTask = nil
                generationID = nil
            }
        }
    }

    @discardableResult
    func dumpIfResident() async -> Bool {
        let wasLoaded = withLock { loadedID != nil }
        if wasLoaded {
            await unload()
            Log.memory.warning("GGUF model dumped by memory pressure")
        }
        return wasLoaded
    }

    // MARK: Helpers

    /// Resolve the experimental draft into Beet Code's managed model cache.
    /// Some llama.cpp builds leave their HF draft shortcut with an empty
    /// path, so the app owns this one-file download and launches the server
    /// with an explicit local checkpoint. Exact sizing rejects partial files.
    private static func cachedDFlashDraftPath(for draft: Planner.DFlashDraft) async throws -> String {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = support
            .appendingPathComponent("BeetCode/Models/.DFlash", isDirectory: true)
        let destination = directory.appendingPathComponent(draft.fileName)
        if fileSize(at: destination) == draft.diskBytes {
            return destination.path
        }

        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 1_200
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (temporary, response) = try await session.download(from: draft.sourceURL)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode)
        else {
            throw URLError(.badServerResponse)
        }
        guard fileSize(at: temporary) == draft.diskBytes else {
            throw GGUFError.serverFailedToStart(
                "the downloaded DFlash checkpoint was incomplete")
        }

        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: temporary, to: destination)
        return destination.path
    }

    private static func fileSize(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return values?.fileSize.map(Int64.init)
    }

    /// Spawns llama-server (plus its crash watchdog) and waits for the health
    /// endpoint. Returns nil when the server never answers — the caller may
    /// retry with different arguments or the previously working runtime.
    private func launchServer(
        binary: URL, modelPath: String,
        contextSize: Int, speculation: Planner.Speculation,
        mmprojPath: String? = nil,
        loraPath: String? = nil,
        timeout: TimeInterval = 120,
        cpuPle: Bool = false
    ) async throws -> (child: Process, watchdog: Process, port: Int)? {
        let serverPort = Self.freePort()
        let child = Process()
        child.executableURL = binary
        child.arguments = Planner.serverArguments(
            modelPath: modelPath, port: serverPort,
            contextSize: contextSize, speculation: speculation,
            performanceProfile: Planner.PerformanceProfile.recommended(
                for: DeviceProfile.current()),
            mmprojPath: mmprojPath,
            loraPath: loraPath,
            loraScale: loraScale,
            cpuPle: cpuPle)
        let metadata = GGUFMetadata.read(from: URL(fileURLWithPath: modelPath))
        if metadata?.architecture == "lfm3", mmprojPath != nil {
            child.arguments? += ["--reasoning", "off"]
        }
        let packedPrism = [141, 142, 143].contains(metadata?.fileType ?? -1)
        if packedPrism { child.arguments? += Planner.prismTuningArguments }
        child.environment = ShellRunner.sanitizedEnvironment()
            .merging(packedPrism ? Planner.prismEnvironment : [:]) { _, prismValue in prismValue }
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice

        do {
            try child.run()
        } catch {
            Log.engine.warning("llama-server could not start: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        // Quit-safety net: if the app exits without an unload (window close,
        // ⌘Q with a model resident), the app delegate SIGTERMs registered
        // children — otherwise a multi-GB llama-server outlives the app.
        ChildProcessRegistry.register(child)
        // Crash-safety net: SIGABRT skips willTerminate, so a watchdog shell
        // kills the server if the app process disappears (see Planner).
        let watchdog = Process()
        watchdog.executableURL = URL(fileURLWithPath: "/bin/sh")
        watchdog.arguments = Planner.janitorCommand(
            serverPID: child.processIdentifier,
            parentPID: ProcessInfo.processInfo.processIdentifier)
        watchdog.standardOutput = FileHandle.nullDevice
        watchdog.standardError = FileHandle.nullDevice
        try? watchdog.run()

        // Wait for the HTTP health endpoint (model page-in can take a while).
        let healthy = await waitForHealthy(port: serverPort, process: child, timeout: timeout)
        guard healthy else {
            child.terminate()
            watchdog.terminate()
            ChildProcessRegistry.unregister(child)
            return nil
        }
        return (child, watchdog, serverPort)
    }

    /// Polls the server's model endpoint until it answers or the deadline /
    /// process death arrives.
    private func waitForHealthy(port: Int, process: Process, timeout: TimeInterval) async -> Bool {
        let url = URL(string: "http://127.0.0.1:\(port)/v1/models")!
        let session = URLSession(configuration: .ephemeral)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !process.isRunning { return false }
            if let (_, response) = try? await session.data(from: url),
               let http = response as? HTTPURLResponse, http.statusCode == 200 {
                session.finishTasksAndInvalidate()
                return true
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        session.finishTasksAndInvalidate()
        return false
    }

    /// SSDBacking derived purely from a sniffed GGUF header (self-detecting
    /// path for the unpooled engine). nil when the file declares no PLE table
    /// or its size is unknowable.
    nonisolated static func ssdBackingFromMetadata(
        _ metadata: GGUFMetadata?, diskBytes: Int64
    ) -> SSDBacking? {
        guard let metadata, metadata.isPleCapable, let pleBytes = metadata.pleTableBytes,
              diskBytes > pleBytes
        else { return nil }
        return SSDBacking(
            residentBytes: diskBytes - pleBytes,
            pagedBytes: pleBytes)
    }

    /// Synchronous probe cache — NSLock is unavailable across `await`, so the
    /// locking lives inside sync methods the async wrapper touches briefly.
    private final class LazyModeProbeCache: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: Bool] = [:]
        func get(_ key: String) -> Bool? {
            lock.lock()
            defer { lock.unlock() }
            return values[key]
        }
        func set(_ key: String, _ value: Bool) {
            lock.lock()
            defer { lock.unlock() }
            values[key] = value
        }
    }
    private nonisolated(unsafe) static let lazyModeProbeCache = LazyModeProbeCache()

    /// True when a llama-server binary understands `--lazy-mode` (PLE paging).
    /// Probed once per binary by running `--help` — a ~30 ms subprocess that
    /// prevents launching a 20 GB model against a runtime that would reject
    /// the flag after health-wait.
    nonisolated static func binarySupportsLazyMode(_ binary: URL) async -> Bool {
        let key = binary.path
        if let cached = lazyModeProbeCache.get(key) {
            return cached
        }
        let process = Process()
        process.executableURL = binary
        process.arguments = ["--help"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        var supported = false
        do {
            try process.run()
            let deadline = Date().addingTimeInterval(10)
            while process.isRunning && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if process.isRunning { process.terminate() }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            supported = String(data: data, encoding: .utf8)?.contains("--lazy-mode") == true
        } catch {
            supported = false
        }
        lazyModeProbeCache.set(key, supported)
        return supported
    }

    /// Locates `llama-server`: PATH first (Homebrew installs link it), then
    /// the canonical Homebrew prefix. Absence is reported with install
    /// guidance instead of a cryptic spawn error.
    nonisolated static func resolveServerBinary() throws -> URL {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/local/bin:/usr/bin:/bin"
        for dir in path.split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(dir)).appendingPathComponent("llama-server")
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        let homebrew = URL(fileURLWithPath: "/opt/homebrew/bin/llama-server")
        if FileManager.default.isExecutableFile(atPath: homebrew.path) {
            return homebrew
        }
        throw GGUFError.serverBinaryMissing(
            "llama-server not found. Install llama.cpp (brew install llama.cpp) to run GGUF models.")
    }

    /// An ephemeral loopback port: bind port 0, read the assignment, close.
    nonisolated static func freePort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return 8901 }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindResult = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { return 8901 }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &actual) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(fd, sa, &length)
            }
        }
        guard nameResult == 0 else { return 8901 }
        return Int(UInt16(bigEndian: actual.sin_port))
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// Engines that can pre-fill their prompt cache with a session's stable head
/// (tool block, reasoning line, system prompt) before the first real turn.
protocol SystemPrefixPriming: AnyObject, Sendable {
    func primeSystemPrefix(_ system: String, maxTokens: Int?) async
}

