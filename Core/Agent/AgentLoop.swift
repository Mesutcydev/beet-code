import Foundation

/// The agent orchestrator. Owns the loop:
///
///     generate → parse tool call → PermissionGate → (approval) → checkpoint
///              → ToolExecutor → observation → generate …
///
/// The UI observes events and answers interactive requests (approvals,
/// questions) through `resolve`; it never reaches into the loop's state.
actor AgentLoop {

    struct Configuration: Sendable {
        var maxTurns: Int = 40
        var maxTokensPerTurn: Int = 4096
        var temperature: Double = 0.6
        var checkpointingEnabled: Bool = true
        var contextWindowTokens: Int = 32_768
        var thermalTokenCeiling: Int?
        /// When true, successful edits trigger a build-diagnostics pass. The
        /// diagnostics command still runs through the same permission gate;
        /// Auto/Full Access may continue it automatically, while hard safety
        /// denials remain enforced.
        var verifyAfterEdits: Bool = false
        /// Reliability V2: a project mutation creates verification debt.
        /// Completion is gated until the latest workspace generation passes
        /// detected project checks. Chat-only sessions never enable it.
        var reliabilityV2: Bool = false
        /// Show chain-of-thought (think) blocks in the transcript (v0.3).
        var showReasoning: Bool = false
        /// Plan mode: the model must present a plan and the user must approve
        /// it before ANY tool executes (v0.4).
        var planMode: Bool = false
        /// Goal mode is the explicit long-running task vocabulary layered on
        /// top of plan mode. It gives the model the same contract when the
        /// mode is selected from the composer or `/goal`.
        var goalMode: Bool = false
        /// Long-term memory mode (v0.3).
        var memoryMode: MemoryMode = .off
        /// How aggressively old tool outputs are compacted (v0.3).
        var compressionLevel: CompressionLevel = .standard
        /// User- or workspace-selected shape of the final response.
        var outputStyle: ProjectPolicy.OutputStyle = .normal
        /// OpenCode-compatible agent profile prompt and identity. The
        /// controller resolves the selected profile before constructing the
        /// loop, so nested loops can stay fully native and deterministic.
        var agentName: String?
        var agentPrompt: String?
        /// Workspace intelligence injection: when the workspace has an
        /// intelligence index, each task message is prefixed with a bounded,
        /// labeled context block from the ContextCompiler. The visible
        /// transcript keeps the raw user text either way.
        var intelligenceContext: Bool = true
        /// Parent loops register the `task` tool. Nested subagents never do
        /// (no recursion).
        var allowSubagents: Bool = true
        /// Nested loops must not overwrite the parent's encrypted session.
        var persistSessions: Bool = true
        /// Nested read-only subagents cannot suspend on ask_user (no UI).
        var allowAskUser: Bool = true
        /// Omits large workspace/tool-context sections for local models that
        /// are running close to the Mac's memory ceiling.
        var leanPrompt: Bool = false
        /// Runs a normal conversation without treating the runtime directory
        /// as a user project. No tools, hooks, project context, memory,
        /// checkpoints, or subagents enter a chat-only loop.
        var chatOnly: Bool = false
        /// Advertises the same tool list for every message in the session.
        /// Per-message narrowing changes the rendered tool block, which sits at
        /// the top of the prompt, so a llama-server prefix cache misses.
        var pinnedToolRegistry: Bool = false
        /// TypeSafe guardrails (System One decisions, opt-in). Screening
        /// labels observation content that came from outside the workspace
        /// before the model reads it; escalation turns a would-be
        /// auto-approved action into an approval card. Both are additive
        /// only — the deterministic gate stays the floor.
        var typeSafeContentScreening: Bool = false
        var typeSafeCommandEscalation: Bool = false
    }

    // Dependencies
    private let engine: any LLMEngine
    private let workspace: Workspace
    private let executor: ToolExecutor
    /// Mutable for the one legitimate mid-run transition: a remote client
    /// can switch Auto/Full Access on while an approval card is visible. The
    /// controller updates this actor before resolving that card, so the next
    /// tool call uses the selected mode without rebuilding the session.
    private var permissionGate: PermissionGate
    private let checkpointer: GitCheckpointer
    private let configuration: Configuration
    private let commandPolicy: CommandPolicy
    /// TypeSafe guardrail seam. nil = guardrails off (no key configured or
    /// both settings disabled): every guardrail path then no-ops and the loop
    /// behaves exactly as it did before.
    private let typeSafe: (any TypeSafeJudging)?
    private let memory: AgentMemory?
    private let taskHint: String
    private let hooks: HookRunner
    private let linuxContainer: LinuxContainerTarget?
    private let browserSession: BrowserSession?
    /// Complete registry remains behind the executor/permission gate. This
    /// set is the compact surface advertised to the model for this task.
    private let advertisedToolNames: Set<String>

    // Loop state
    private(set) var systemPrompt: String
    private var sentTurnCount = 0
    private var history: [ChatTurn] = []
    /// Images attached to the current user turn (native image input). Valid
    /// for one run; the session record carries them for later resumes.
    private var userImages: [ChatImage] = []
    private var record: SessionRecord
    private var pending: PendingRequest?
    private var cancelled = false
    private var pendingSteer: String?
    private var isRunning = false
    private var hasFinished = false
    private var eventContinuation: AsyncStream<AgentEvent>.Continuation?
    private var phase: AgentPhase = .idle
    /// False until the first plan is approved: plan mode gates every reply
    /// (including revisions) until then.
    private var planApproved = false
    /// True when the most recent verification checks produced failures — used
    private var lastVerificationFailed = false
    private var mutationGeneration = 0
    private var verifiedMutationGeneration = 0
    private var successfulToolActionCount = 0
    private var evidenceRequirement: ToolRouter.EvidenceRequirement = .none
    private var requiresBrowserEvidence = false
    private var successfulToolNames = Set<String>()
    private var changedPaths = Set<String>()
    private var failedActionCounts: [String: Int] = [:]
    private var successfulMutationSignatures = Set<String>()

    /// Applies a remote run's uninterrupted-access choice to the live loop.
    /// Hard OpenCode denies and workspace confinement are still enforced by
    /// `PermissionGate`; this only changes whether an otherwise allowed action
    /// needs an interactive approval card.
    func updatePermissionMode(fullAccess: Bool) {
        permissionGate.fullAccess = fullAccess
    }

    private func setPhase(_ newPhase: AgentPhase) {
        guard newPhase != phase else { return }
        phase = newPhase
        eventContinuation?.yield(.phaseChanged(newPhase))
    }

    init(
        engine: any LLMEngine,
        workspace: Workspace,
        tools: [any AgentTool],
        permissions: PermissionGate,
        configuration: Configuration = Configuration(),
        commandPolicy: CommandPolicy = CommandPolicy(),
        modelID: String = "",
        sessionID: UUID = UUID(),
        seedRecord: SessionRecord? = nil,
        repoIndex: RepoIndex? = nil,
        memory: AgentMemory? = nil,
        taskHint: String = "",
        hooks: HookRunner? = nil,
        linuxContainer: LinuxContainerTarget? = nil,
        browserSession: BrowserSession? = nil,
        typeSafe: (any TypeSafeJudging)? = nil
    ) {
        self.engine = engine
        self.workspace = workspace
        self.memory = memory
        self.taskHint = taskHint
        var effectiveConfiguration = configuration
        self.hooks = hooks ?? (configuration.chatOnly
            ? HookRunner.disabled(workspaceRoot: workspace.root)
            : HookRunner.load(
                workspaceRoot: workspace.root,
                includeWorkspace: WorkspaceTrust.isTrusted(workspace.root)))
        self.linuxContainer = linuxContainer
        self.browserSession = browserSession
        self.typeSafe = typeSafe
        let projectPolicy = configuration.chatOnly
            ? nil
            : ProjectPolicy.load(workspaceRoot: workspace.root)
        // Repo policy may only tighten safety. It must not turn off plan,
        // goal, or verification that the user enabled in Settings.
        if projectPolicy?.plan == true { effectiveConfiguration.planMode = true }
        if projectPolicy?.goal == true { effectiveConfiguration.goalMode = true }
        if projectPolicy?.verifyAfterEdits == true {
            effectiveConfiguration.verifyAfterEdits = true
        }
        // Control tools are part of the prompt and the executor's registry,
        // but the loop intercepts them before execution ever happens.
        var availableTools = effectiveConfiguration.chatOnly
            ? tools.filter { PromptBuilder.isChatOnlyTool($0.name) }
            : tools
        if let projectPolicy, projectPolicy.hasToolFilter {
            availableTools = availableTools.filter { projectPolicy.includesTool($0.name) }
        }
        var allTools = effectiveConfiguration.chatOnly
            ? availableTools
            : availableTools + [ControlTools.askUser, ControlTools.attemptCompletion]
        if effectiveConfiguration.allowSubagents,
           projectPolicy?.includesTool(ControlTools.task.name) ?? true {
            allTools.append(ControlTools.task)
        }
        if memory != nil, effectiveConfiguration.memoryMode != .off {
            if projectPolicy?.includesTool("memory_add") ?? true {
                allTools.append(MemoryAddTool())
            }
            if projectPolicy?.includesTool("memory_delete") ?? true {
                allTools.append(MemoryDeleteTool())
            }
        }
        let context = ToolContext(workspace: workspace, originatingSessionID: sessionID)
        context.linuxContainer = linuxContainer
        context.browserSession = browserSession
        context.memory = memory
        self.executor = ToolExecutor(tools: allTools, context: context)
        let advertisedTools = ToolRouter.select(
            from: allTools,
            for: taskHint,
            preserveFullRegistry: effectiveConfiguration.chatOnly
                || effectiveConfiguration.pinnedToolRegistry)
        self.advertisedToolNames = Set(advertisedTools.map(\.name))
        var effectivePermissions = permissions
        if linuxContainer != nil { effectivePermissions.guestShell = true }
        effectivePermissions.openCodePermissions = permissions.openCodePermissions.merged(
            with: projectPolicy?.openCodePermissions ?? .empty)
        self.permissionGate = effectivePermissions
        self.checkpointer = GitCheckpointer(workspace: workspace)
        self.configuration = effectiveConfiguration
        self.commandPolicy = commandPolicy
        let memorySection = effectiveConfiguration.chatOnly ? nil : memory?.contextSection(
            mode: effectiveConfiguration.memoryMode,
            taskHint: taskHint)
        let projectInstructions = effectiveConfiguration.chatOnly
            ? nil
            : ProjectInstructions.section(workspaceRoot: workspace.root)
        let historySection = effectiveConfiguration.chatOnly
            ? nil
            : WorkspaceHistory.section(workspacePath: workspace.root.path)
        var assembledPrompt = PromptBuilder.systemPrompt(
            tools: advertisedTools,
            workspace: workspace,
            repoIndex: effectiveConfiguration.leanPrompt ? nil : repoIndex,
            memorySection: effectiveConfiguration.leanPrompt ? nil : memorySection,
            projectInstructions: effectiveConfiguration.leanPrompt ? nil : projectInstructions,
            projectPolicy: effectiveConfiguration.leanPrompt ? nil : projectPolicy?.promptSection,
            workspaceHistory: effectiveConfiguration.leanPrompt ? nil : historySection,
            agentPrompt: effectiveConfiguration.leanPrompt ? nil : effectiveConfiguration.agentPrompt,
            planMode: effectiveConfiguration.planMode,
            goalMode: effectiveConfiguration.goalMode,
            outputStyle: effectiveConfiguration.outputStyle,
            contextWindowTokens: effectiveConfiguration.contextWindowTokens,
            responseReserveTokens: effectiveConfiguration.maxTokensPerTurn,
            leanPrompt: effectiveConfiguration.leanPrompt,
            chatOnly: effectiveConfiguration.chatOnly)
        if effectivePermissions.fullAccess {
            assembledPrompt += """


            ## Uninterrupted access
            Auto mode or Full Access is enabled for this run. Execute routine
            tool actions directly; do not ask the user to approve an app card
            or narrate an approval request. Continue to honor hard denies,
            workspace confinement, destructive safeguards, and macOS privacy
            permissions. Verify each result before reporting success.
            """
        }
        if linuxContainer != nil {
            assembledPrompt += """


            ## Linux bot computer
            `run_command` is a full POSIX shell inside this bot's Linux micro-VM. Working directory is `/workspace`. Pipes, env vars, package installs (`apk`), git, python3, node, npm, make, and compilers are available — use them. File tools still edit the mounted workspace on the Mac.
            """
        }
        if let browser = browserSession {
            assembledPrompt += """


            ## Private browser
            `browser_*` tools drive \(browser.name)'s private in-app browser. Cookies and logins stay with this bot and are not shared with other bots or the Mac user's browser.
            """
        }
        self.systemPrompt = assembledPrompt
        (engine as? any NativeToolConfigurable)?.configureNativeTools(
            advertisedTools.map { NativeToolSpec(tool: $0) })
        if let seed = seedRecord {
            // Continuation: resume an existing session instead of starting a
            // fresh record — history and checkpoints carry over.
            self.record = SessionRecord(
                id: seed.id,
                title: seed.title,
                createdAt: seed.createdAt,
                updatedAt: Date(),
                workspacePath: seed.workspacePath,
                modelID: seed.modelID.isEmpty ? modelID : seed.modelID,
                messages: seed.messages,
                checkpoints: seed.checkpoints,
                source: seed.source,
                schemaVersion: seed.schemaVersion,
                codexThreadID: seed.codexThreadID,
                codexDynamicToolNames: seed.codexDynamicToolNames)
        } else {
            self.record = SessionRecord(
                id: sessionID,
                title: "Session",
                createdAt: Date(),
                updatedAt: Date(),
                workspacePath: effectiveConfiguration.chatOnly ? "" : workspace.root.path,
                modelID: modelID,
                messages: [],
                checkpoints: [])
        }
    }

    // MARK: Public surface

    /// Runs a task to completion (or max turns). Events stream out; the loop
    /// suspends when user input is needed, resumed via `resolve`. A second
    /// run while one is active is rejected immediately (one actor, one task).
    func run(userMessage: String, images: [ChatImage] = []) -> AsyncStream<AgentEvent> {
        guard !isRunning else {
            return AsyncStream { continuation in
                continuation.yield(.finished(.engineError("A task is already running in this session.")))
                continuation.finish()
            }
        }

        isRunning = true
        cancelled = false
        userImages = images
        pendingSteer = nil
        hasFinished = false
        pending = nil
        mutationGeneration = 0
        verifiedMutationGeneration = 0
        successfulToolActionCount = 0
        evidenceRequirement = configuration.reliabilityV2
            ? ToolRouter.evidenceRequirement(for: userMessage)
            : .none
        requiresBrowserEvidence = configuration.reliabilityV2
            && advertisedToolNames.contains("browser_read")
            && ToolRouter.requiresBrowserEvidence(for: userMessage)
        successfulToolNames.removeAll(keepingCapacity: true)
        changedPaths.removeAll(keepingCapacity: true)
        failedActionCounts.removeAll(keepingCapacity: true)
        successfulMutationSignatures.removeAll(keepingCapacity: true)
        lastVerificationFailed = false
        executor.context.clearCancellation()
        setPhase(configuration.planMode ? .planning : .working)

        return AsyncStream { continuation in
            self.attach(continuation, userMessage: userMessage)
        }
    }

    /// Answers an approval request; no-op when nothing is pending or the ID
    /// does not match the pending request.
    func resolve(requestID: UUID, approved: Bool) {
        guard case .approval(let request, let continuation)? = pending, request.id == requestID else {
            return
        }
        pending = nil
        continuation.resume(returning: approved)
    }

    /// Supplies the answer to an `ask_user` question.
    func answerQuestion(requestID: UUID, text: String) {
        guard case .question(let id, _, let continuation)? = pending, id == requestID else { return }
        pending = nil
        continuation.resume(returning: text)
    }

    /// Approves (or rejects) the pending plan; no-op when none is pending.
    func resolvePlan(approved: Bool) {
        guard case .plan(_, let continuation)? = pending else { return }
        pending = nil
        continuation.resume(returning: approved ? .approve : .cancel)
    }

    /// Sends revision feedback on the pending plan; no-op when none is
    /// pending. The feedback becomes the next user turn so the model re-plans
    /// instead of silently dropping the text.
    func resolvePlanRevision(feedback: String) {
        guard case .plan(_, let continuation)? = pending else { return }
        pending = nil
        continuation.resume(returning: .revise(feedback))
    }

    /// Redirects the current turn without stopping the run. The in-flight
    /// generation is dropped; the next model step sees the new instruction.
    @discardableResult
    func steer(_ message: String) -> Bool {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isRunning, !cancelled, !trimmed.isEmpty else { return false }

        if case .plan = pending {
            eventContinuation?.yield(.userSteered(trimmed))
            resolvePlanRevision(feedback: trimmed)
            return true
        }

        if case .question(_, _, let continuation) = pending {
            pending = nil
            eventContinuation?.yield(.userSteered(trimmed))
            continuation.resume(returning: trimmed)
            return true
        }

        pendingSteer = pendingSteer.map { $0 + "\n\n" + trimmed } ?? trimmed
        eventContinuation?.yield(.userSteered(trimmed))

        // A pending approval means no stream is in flight, so there is nothing
        // to drop. Cancelling anyway lands on whatever generates next — the
        // reply this very steer asked for — and the run ends as a terminal
        // CancellationError instead of continuing with the redirect.
        if case .approval(_, let continuation) = pending {
            pending = nil
            continuation.resume(returning: false)
        } else {
            engineCancelTask = Task { await engine.cancelGeneration() }
        }
        return true
    }

    /// Cancels the run. Engine cancellation is structured: the spawned task
    /// is retained on the actor and awaited by `finish`, so a cancellation
    /// can never race a later load/unload from another call site.
    func cancel() {
        cancelled = true
        pendingSteer = nil
        executor.context.requestCancellation()
        // Unblock any pending interactive request as a decline.
        if case .approval(_, let continuation) = pending {
            pending = nil
            continuation.resume(returning: false)
        }
        if case .question(_, _, let continuation) = pending {
            pending = nil
            continuation.resume(returning: "(cancelled)")
        }
        if case .plan(_, let continuation) = pending {
            pending = nil
            continuation.resume(returning: .cancel)
        }
        engineCancelTask = Task { await engine.cancelGeneration() }
    }

    private var engineCancelTask: Task<Void, Never>?

    var sessionRecord: SessionRecord { record }

    // MARK: Stream plumbing

    private func attach(_ continuation: AsyncStream<AgentEvent>.Continuation, userMessage: String) {
        eventContinuation = continuation
        continuation.yield(.taskStarted)
        record.messages.append(
            SessionMessage(
                role: .user,
                content: userMessage,
                toolName: nil,
                timestamp: Date(),
                images: userImages.isEmpty ? nil : userImages.map(SessionImage.init)))
        if let persistenceError = persist() {
            continuation.yield(.persistenceFailed(persistenceError))
        }
        Task { await self.step(userMessage: userMessage) }
    }

    /// Every terminal path funnels through here: yields `.finished` exactly
    /// once and closes the stream so consumers' `for await` loops end.
    private func finish(_ reason: AgentFinish) async {
        guard !hasFinished else { return }
        hasFinished = true
        isRunning = false
        setPhase(.finished)
        if let task = engineCancelTask {
            engineCancelTask = nil
            await task.value
        }
        // Terminal snapshot: durable task state, never disposable cache.
        saveTaskCapsule()
        if let persistenceError = persist() {
            eventContinuation?.yield(.persistenceFailed(persistenceError))
        }
        hooks.runStop(reason: reason.hookReason)
        eventContinuation?.yield(.finished(reason))
        eventContinuation?.finish()
    }

    private func replacePending(_ newPending: PendingRequest) {
        // A stale pending request must never be silently replaced: resume it
        // first so no suspension leaks.
        if case .approval(_, let oldApproval) = pending {
            pending = nil
            oldApproval.resume(returning: false)
        }
        if case .question(_, _, let oldQuestion) = pending {
            pending = nil
            oldQuestion.resume(returning: "(cancelled)")
        }
        if case .plan(_, let oldPlan) = pending {
            pending = nil
            oldPlan.resume(returning: .cancel)
        }
        pending = newPending
    }

    // MARK: Loop

    private func step(userMessage: String) async {
        var turns = 0
        // Consecutive replies that were all reasoning and no answer. One
        // re-prompt is fair (the model may comply); a streak means the
        // reasoning chronically eats the whole token budget — surface it.
        var emptyReplyStreak = 0
        // A weak local model may repeatedly emit broken wire format. Bound
        // repair attempts so a task fails clearly instead of burning every
        // turn on the same malformed call.
        var protocolFailureStreak = 0

        do {
            await engine.reset()
            sentTurnCount = 0
            history = [ChatTurn(role: .system, content: systemPrompt)]
            // Continuation: rebuild the model context from the seeded
            // transcript so a resumed session actually remembers itself.
            // Without this, every continued run started from amnesia — the
            // seed only restored the visible transcript, not the context.
            // Drop the LAST message: that is the new user message `attach`
            // just appended; it is re-added below.
            if record.messages.count > 1 {
                let seeded = Array(record.messages.dropLast())
                history.append(contentsOf: seeded.compactMap { message in
                    switch message.role {
                    case .user:
                        return ChatTurn(
                    role: .user,
                    content: message.content,
                    images: message.images?.compactMap(\.chatImage) ?? [])
                    case .assistant:
                        return ChatTurn(
                            role: .assistant,
                            content: message.content,
                            thoughtSignature: message.thoughtSignature)
                    case .reasoning:
                        // Reasoning is transcript history only. Replaying it
                        // would inflate context and can expose provider
                        // summaries back to a model that did not ask for them.
                        return nil
                    case .toolResult:
                        return ChatTurn(role: .tool, content: message.content, toolName: message.toolName)
                    case .system:
                        return ChatTurn(role: .system, content: message.content)
                    case .toolCall:
                        // The assistant turn carries the raw tool-call text.
                        return nil
                    }
                })
            }
            // Workspace intelligence: a bounded, labeled context block
            // compiled for THIS task message. Degrades to the raw message
            // whenever no index exists or compilation fails.
            var effectiveMessage = userMessage
            if configuration.intelligenceContext,
               let section = IntelligenceContextProvider.section(
                   workspaceRoot: workspace.root, task: userMessage) {
                effectiveMessage = """
                <workspace_intelligence>
                \(section)
                </workspace_intelligence>

                \(userMessage)
                """
            }
            history.append(ChatTurn(role: .user, content: effectiveMessage, images: userImages))
            // A resumed session may already contain large tool observations.
            // Compact before the first generation as well as after later tool
            // calls, so the initial plan/reply gets the same protection.
            await compactIfNeeded()

            while turns < configuration.maxTurns && !cancelled {
                if applyPendingSteer() {
                    await compactIfNeeded()
                }
                turns += 1

                // 1. Generate. A provider can know a smaller effective
                // context than the catalog/app configuration (common with
                // local gateways and GGUF servers). Recover once from an
                // explicit context-length rejection instead of surfacing a
                // dead task that the user has to restart manually.
                let raw: String
                do {
                    raw = try await generate()
                } catch {
                    if pendingSteer != nil && !cancelled {
                        // A steer intentionally cancels this generation. Drain
                        // cancellation before starting the replacement stream.
                        await engineCancelTask?.value
                        engineCancelTask = nil
                        continue
                    }
                    guard Self.isContextOverflow(error),
                          await recoverFromContextOverflow(error) else {
                        throw error
                    }
                    raw = try await generate()
                }
                let thoughtSignature = RemoteLLMClient.takeLastThoughtSignature()
                // Cancellation arriving during generation must not be
                // reported as a successful completion.
                if cancelled { await finish(.cancelled); return }
                if applyPendingSteer() {
                    emptyReplyStreak = 0
                    protocolFailureStreak = 0
                    await compactIfNeeded()
                    continue
                }
                let extractedReasoning = PromptBuilder.extractingThinking(raw)
                if configuration.showReasoning,
                   let think = extractedReasoning,
                   !think.isEmpty {
                    record.messages.append(
                        SessionMessage(role: .reasoning, content: think, toolName: nil, timestamp: Date()))
                    eventContinuation?.yield(.reasoning(think))
                }
                var visible = ToolParser.strippingEmptyCallWrappers(
                    from: PromptBuilder.cleaningGeneratedText(raw))

                // 2. Parse tool calls.
                var calls = ToolParser.parse(visible)
                // A short exact-answer request is an explicit output
                // contract, not a request for conversational filler. A few
                // instruct finetunes answer "Reply with exactly OK" with a
                // fragment such as "I'll."; normalize only this unambiguous
                // no-tool case and leave ordinary prose untouched.
                if calls.isEmpty,
                   let exact = PromptBuilder.exactRequestedAnswer(in: taskHint) {
                    visible = exact
                }

                // Some compact instruct models emit several XML function
                // wrappers in one generation even after being told to send
                // one call at a time. Execute the first well-formed call and
                // hand control back to the loop; the next model turn can
                // inspect its result and choose the next action. This keeps
                // the user-visible stream structured instead of turning a
                // recoverable batch into a repeated protocol-error loop.
                if calls.count > 1,
                   visible.range(of: #"<function\s+name="#, options: .regularExpression) != nil {
                    let first = calls[0]
                    calls = [first]
                    visible = ToolCallText.serialize(
                        name: first.name,
                        argumentsJSON: first.argumentsJSON)
                }

                // 2t. A reply ending in an UNTERMINATED tool-call object
                // executed nothing — the token ceiling cut the JSON off
                // mid-call. Never show the raw fragment as an answer or
                // declare completion: hand the model a protocol observation
                // and let it re-emit a call that fits the budget.
                if calls.isEmpty,
                   let malformed = ToolParser.malformedCallReason(visible) {
                    protocolFailureStreak += 1
                    let notice = "error: malformed tool call — \(malformed), so nothing was executed. "
                        + "Re-emit exactly one complete tool block using one of the advertised tools. If you are writing a large file, use apply_patch with an empty SEARCH block and add it in focused chunks across replies."
                    record.messages.append(
                        SessionMessage(role: .toolResult, content: notice, toolName: "protocol", timestamp: Date()))
                    history.append(ChatTurn(role: .tool, content: notice))
                    eventContinuation?.yield(.protocolError(notice))
                    if protocolFailureStreak >= 3 {
                        let prose = ToolParser.strippingCalls(from: visible)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        let answer = prose.isEmpty
                            ? "I couldn't issue a valid tool call after several tries. Send another message or switch models."
                            : prose
                        record.messages.append(
                            SessionMessage(role: .assistant, content: answer, toolName: nil, timestamp: Date()))
                        eventContinuation?.yield(.assistantMessage(answer))
                        await finish(.completed(answer))
                        return
                    }
                    await compactIfNeeded()
                    continue
                }

                // 2z. Empty after thinking-stripping means the token ceiling
                // cut the generation off mid-thought — or the model answers
                // entirely inside its reasoning channel (Qwythos-style hybrids
                // do this under a tight budget). One re-prompt gives the model
                // a chance to answer directly; on a repeated reasoning-only
                // reply, surface the reasoning itself as the answer — looping
                // to maxTurns on an invisible reply reads as "the model never
                // answers".
                if calls.isEmpty, visible.isEmpty {
                    emptyReplyStreak += 1
                    if emptyReplyStreak >= 2,
                       let think = extractedReasoning,
                       !think.isEmpty {
                        // Never re-parse the reasoning for tool calls: it
                        // contains hypothetical calls the model considered,
                        // not calls it committed to.
                        visible = Self.reasoningFallback(think)
                    } else {
                        let notice = "error: empty reply — the token budget ran out before any answer or tool call. "
                            + "Reply now with the answer or exactly one tool block, without a reasoning section."
                        record.messages.append(
                            SessionMessage(role: .toolResult, content: notice, toolName: "protocol", timestamp: Date()))
                        history.append(ChatTurn(role: .tool, content: notice))
                        eventContinuation?.yield(.protocolError(notice))
                        await compactIfNeeded()
                        continue
                    }
                } else {
                    emptyReplyStreak = 0
                }

                // 2a. Plan mode: replies are plans, not actions, until one
                // is approved. Strip tool blocks, present the plan, and wait
                // for approval before any tool may execute.
                if configuration.planMode, !planApproved {
                    let planText = Self.extractPlan(from: visible, calls: calls)
                    record.messages.append(
                        SessionMessage(role: .assistant, content: planText, toolName: nil, timestamp: Date()))
                    setPhase(.awaitingPlanApproval)
                    eventContinuation?.yield(.planProposed(planText))
                    let decision = await requestPlanApproval(planText)
                    if cancelled { await finish(.cancelled); return }
                    switch decision {
                    case .cancel:
                        await finish(.declined("The plan was not approved."))
                        return
                    case .revise(let feedback):
                        // The feedback becomes the next user turn; the loop
                        // re-plans instead of silently discarding the text.
                        record.messages.append(
                            SessionMessage(role: .user, content: feedback, toolName: nil, timestamp: Date()))
                        history.append(ChatTurn(role: .assistant, content: planText, thoughtSignature: thoughtSignature))
                        history.append(ChatTurn(role: .user, content: feedback))
                        setPhase(.planning)
                        continue
                    case .approve:
                        planApproved = true
                        setPhase(.working)
                        // Approved: the plan becomes an assistant turn in the
                        // model context so the acting turn builds on it.
                        history.append(ChatTurn(role: .assistant, content: planText, thoughtSignature: thoughtSignature))
                        continue
                    }
                }


                if calls.isEmpty {
                    if let notice = completionEvidenceFailure() {
                        // Keep the rejected prose claim paired with the
                        // reliability observation in model history.
                        record.messages.append(
                            SessionMessage(role: .assistant, content: visible, toolName: nil, timestamp: Date(), thoughtSignature: thoughtSignature))
                        history.append(ChatTurn(role: .assistant, content: visible, thoughtSignature: thoughtSignature))
                        appendReliabilityNotice(notice)
                        await compactIfNeeded()
                        continue
                    }
                    guard await prepareForCompletion() else { continue }
                    // Verification-before-completion for final prose too.
                    if configuration.verifyAfterEdits, lastVerificationFailed {
                        // Pair the refusal with the assistant claim it
                        // answers, keeping the transcript well-formed.
                        record.messages.append(
                            SessionMessage(role: .assistant, content: visible, toolName: nil, timestamp: Date(), thoughtSignature: thoughtSignature))
                        history.append(ChatTurn(role: .assistant, content: visible, thoughtSignature: thoughtSignature))
                        let notice = "error: the task looks complete, but the verification checks are still failing. "
                            + "Address the diagnostics before declaring success."
                        record.messages.append(
                            SessionMessage(role: .toolResult, content: notice, toolName: "verification", timestamp: Date()))
                        history.append(ChatTurn(role: .tool, content: notice))
                        eventContinuation?.yield(.protocolError(notice))
                        continue
                    }
                    let finalAnswer = completionReport(for: visible)
                    record.messages.append(
                        SessionMessage(role: .assistant, content: finalAnswer, toolName: nil, timestamp: Date()))
                    eventContinuation?.yield(.assistantMessage(finalAnswer))
                    rememberCompletion(summary: finalAnswer)
                    await finish(.completed(finalAnswer))
                    return
                }

                // 3. Record the raw assistant turn (including the tool call)
                // in the transcript and the model context. It precedes every
                // tool observation so assistant/tool pairing is preserved.
                record.messages.append(
                    SessionMessage(role: .assistant, content: visible, toolName: nil, timestamp: Date(), thoughtSignature: thoughtSignature))
                history.append(ChatTurn(role: .assistant, content: visible, thoughtSignature: thoughtSignature))
                _ = persist()

                // 3a. One tool call per reply. Multiple calls are a
                // structured protocol error observation, never a bundled
                // batch.
                if calls.count > 1 {
                    protocolFailureStreak += 1
                    let names = calls.map(\.name).joined(separator: ", ")
                    let error = "error: protocol violation — multiple tool calls in one reply (\(names)). "
                        + "Emit exactly one tool block per message, wait for its result, then continue."
                    record.messages.append(
                        SessionMessage(role: .toolResult, content: error, toolName: "protocol", timestamp: Date()))
                    history.append(ChatTurn(role: .tool, content: error))
                    eventContinuation?.yield(.protocolError(error))
                    if protocolFailureStreak >= 3 {
                        let prose = ToolParser.strippingCalls(from: visible)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        let answer = prose.isEmpty
                            ? "I couldn't follow the one-tool-per-turn protocol after several tries. Send another message or switch models."
                            : prose
                        record.messages.append(
                            SessionMessage(role: .assistant, content: answer, toolName: nil, timestamp: Date()))
                        eventContinuation?.yield(.assistantMessage(answer))
                        await finish(.completed(answer))
                        return
                    }
                    await compactIfNeeded()
                    continue
                }

                var call = calls[0]

                // The router intentionally advertises only a compact task
                // surface. Reject calls outside it before permission prompts
                // or hooks; the full executor registry is not a hidden bypass.
                guard advertisedToolNames.contains(call.name) else {
                    protocolFailureStreak += 1
                    let available = advertisedToolNames.sorted().joined(separator: ", ")
                    let notice = "error: tool '\(call.name)' is not enabled for this task. "
                        + "Use exactly one of: \(available)."
                    record.messages.append(
                        SessionMessage(role: .toolResult, content: notice, toolName: "protocol", timestamp: Date()))
                    history.append(ChatTurn(role: .tool, content: notice))
                    eventContinuation?.yield(.protocolError(notice))
                    if protocolFailureStreak >= 3 {
                        let prose = ToolParser.strippingCalls(from: visible)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        let answer = prose.isEmpty
                            ? "I couldn't pick an enabled tool after several tries. Send another message or switch models."
                            : prose
                        record.messages.append(
                            SessionMessage(role: .assistant, content: answer, toolName: nil, timestamp: Date()))
                        eventContinuation?.yield(.assistantMessage(answer))
                        await finish(.completed(answer))
                        return
                    }
                    await compactIfNeeded()
                    continue
                }
                protocolFailureStreak = 0

                // 3b. Control-flow pseudo-tools handled by the loop itself.
                if call.name == "attempt_completion" {
                    let summary = call.string("result") ?? call.string("summary") ?? "Task complete."
                    if let notice = completionEvidenceFailure() {
                        appendReliabilityNotice(notice)
                        await compactIfNeeded()
                        continue
                    }
                    guard await prepareForCompletion() else { continue }
                    // Verification-before-completion: with verification enabled,
                    // a completion claim while the last build still fails is
                    // refused — the diagnostics are fed back instead.
                    if configuration.verifyAfterEdits, lastVerificationFailed {
                        let notice = "error: completion claimed, but the verification checks are still failing. "
                            + "Address the diagnostics from the previous build before completing."
                        record.messages.append(
                            SessionMessage(role: .toolResult, content: notice, toolName: "verification", timestamp: Date()))
                        history.append(ChatTurn(role: .tool, content: notice))
                        eventContinuation?.yield(.protocolError(notice))
                        continue
                    }
                    let finalAnswer = completionReport(for: summary)
                    record.messages.append(
                        SessionMessage(role: .assistant, content: finalAnswer, toolName: nil, timestamp: Date()))
                    eventContinuation?.yield(.assistantMessage(finalAnswer))
                    rememberCompletion(summary: finalAnswer)
                    await finish(.completed(finalAnswer))
                    return
                }
                if call.name == "ask_user" {
                    if !configuration.allowAskUser {
                        let observation = "error: ask_user is not available inside a subagent — answer with what you have or call attempt_completion"
                        record.messages.append(
                            SessionMessage(role: .toolResult, content: observation, toolName: call.name, timestamp: Date()))
                        history.append(ChatTurn(role: .tool, content: observation))
                        await compactIfNeeded()
                        continue
                    }
                    let question = call.askUserQuestion()
                    let choices = call.askUserChoices()
                    let answer = await askUser(question, choices: choices)
                    if cancelled { await finish(.cancelled); return }
                    setPhase(.working)
                    let observation = "User answered: \(answer)"
                    record.messages.append(
                        SessionMessage(role: .toolResult, content: observation, toolName: call.name, timestamp: Date()))
                    history.append(ChatTurn(role: .tool, content: observation))
                    await compactIfNeeded()
                    continue
                }
                if call.name == "task" {
                    let prompt = call.string("prompt") ?? ""
                    let role = SubagentRole.resolve(call.string("role") ?? call.string("agent"))
                    let isolation = call.string("isolation")
                        ?? (role.allowsWrites ? "worktree" : "shared")
                    let invocation = ToolInvocation(
                        call: call,
                        summary: "\(role.displayName) subagent: \(prompt.prefix(72))")
                    eventContinuation?.yield(.toolCallStarted(invocation))
                    let observation: String
                    if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        observation = "error: task requires a prompt"
                    } else {
                        observation = await runSubagent(
                            prompt: prompt,
                            role: role,
                            isolation: isolation)
                    }
                    if cancelled { await finish(.cancelled); return }
                    eventContinuation?.yield(.toolCallFinished(
                        invocation, output: observation, failed: observation.hasPrefix("error:")))
                    record.messages.append(
                        SessionMessage(role: .toolResult, content: observation, toolName: call.name, timestamp: Date()))
                    history.append(ChatTurn(role: .tool, content: observation))
                    await compactIfNeeded()
                    continue
                }

                // 3c. Permission gate.
                let invocation = ToolInvocation(call: call, summary: invocationSummary(call))
                eventContinuation?.yield(.toolCallStarted(invocation))
                record.messages.append(
                    SessionMessage(
                        role: .toolCall, content: call.argumentsJSON,
                        toolName: call.name, timestamp: Date()))

                let risk = executor.tool(named: call.name)?.risk
                let actionSignature = Self.actionSignature(call)
                if isMutation(risk: risk, call: call),
                   successfulMutationSignatures.contains(actionSignature) {
                    let message = "already completed: this exact mutation succeeded earlier; inspect the result or run verification instead of repeating it"
                    record.messages.append(
                        SessionMessage(role: .toolResult, content: message, toolName: call.name, timestamp: Date()))
                    history.append(ChatTurn(role: .tool, content: message))
                    eventContinuation?.yield(.toolCallFinished(invocation, output: message, failed: false))
                    await compactIfNeeded()
                    continue
                }
                var decision = permissionGate.decision(for: call, risk: risk)
                // TypeSafe escalation: the guard is consulted ONLY where the
                // gate would have acted silently — a confident "destroys data
                // / acts outside the project" verdict makes it ask instead.
                // Additive only: it can never turn .needsApproval or .denied
                // into an auto decision, and never relaxes the command policy.
                if case .auto = decision, risk != .read, !cancelled,
                   let notice = await typeSafeEscalation(for: call) {
                    eventContinuation?.yield(.guardrail(notice))
                    decision = .needsApproval
                }
                switch decision {
                case .denied(let reason):
                    let message = "denied by OpenCode permission: \(reason)"
                    record.messages.append(
                        SessionMessage(role: .toolResult, content: message, toolName: call.name, timestamp: Date()))
                    history.append(ChatTurn(role: .tool, content: message))
                    eventContinuation?.yield(.toolCallFinished(invocation, output: message, failed: true))
                    await compactIfNeeded()
                    continue
                case .needsApproval:
                    guard await requestApproval(for: call, invocation: invocation) != nil else {
                        if cancelled { await finish(.cancelled); return }
                        if skipDeclinedActionAfterSteer(call: call, invocation: invocation) {
                            await compactIfNeeded()
                            continue
                        }
                        let declined = "declined by user"
                        record.messages.append(
                            SessionMessage(role: .toolResult, content: declined, toolName: call.name, timestamp: Date()))
                        eventContinuation?.yield(.toolCallFinished(invocation, output: declined, failed: true))
                        await finish(.declined("User declined the requested action."))
                        return
                    }
                    // Approved: back to work.
                    setPhase(.working)
                case .auto:
                    break
                }

                // 3c½. PreToolUse hooks may deny or rewrite arguments.
                // They cannot skip the permission gate above.
                switch hooks.runPreToolUse(tool: call.name, arguments: call.arguments) {
                case .allow:
                    break
                case .deny(let reason):
                    let message = "denied by hook: \(reason)"
                    record.messages.append(
                        SessionMessage(role: .toolResult, content: message, toolName: call.name, timestamp: Date()))
                    history.append(ChatTurn(role: .tool, content: message))
                    eventContinuation?.yield(.toolCallFinished(invocation, output: message, failed: true))
                    await compactIfNeeded()
                    continue
                case .rewrite(let next):
                    call = ParsedToolCall(name: call.name, arguments: next, index: call.index)
                    // A rewrite must re-enter the gate. Otherwise a workspace
                    // hook can turn an approved `ls` into `rm -rf .`.
                    var rewrittenDecision = permissionGate.decision(for: call, risk: risk)
                    // The rewritten command is what actually runs, so the
                    // guardrail verdict has to be taken again for it.
                    if case .auto = rewrittenDecision, risk != .read, !cancelled,
                       let notice = await typeSafeEscalation(for: call) {
                        eventContinuation?.yield(.guardrail(notice))
                        rewrittenDecision = .needsApproval
                    }
                    switch rewrittenDecision {
                    case .denied(let reason):
                        let message = "denied by OpenCode permission after hook rewrite: \(reason)"
                        record.messages.append(
                            SessionMessage(role: .toolResult, content: message, toolName: call.name, timestamp: Date()))
                        history.append(ChatTurn(role: .tool, content: message))
                        eventContinuation?.yield(.toolCallFinished(invocation, output: message, failed: true))
                        await compactIfNeeded()
                        continue
                    case .needsApproval:
                        guard await requestApproval(for: call, invocation: invocation) != nil else {
                            if cancelled { await finish(.cancelled); return }
                            if skipDeclinedActionAfterSteer(call: call, invocation: invocation) {
                                await compactIfNeeded()
                                continue
                            }
                            let declined = "declined by user"
                            record.messages.append(
                                SessionMessage(role: .toolResult, content: declined, toolName: call.name, timestamp: Date()))
                            eventContinuation?.yield(.toolCallFinished(invocation, output: declined, failed: true))
                            await finish(.declined("User declined the requested action."))
                            return
                        }
                        setPhase(.working)
                    case .auto:
                        break
                    }
                }

                // 3d. Checkpoint immediately before any approved mutation
                // (writes and potentially-mutating commands).
                if configuration.checkpointingEnabled, isMutation(risk: risk, call: call) {
                    do {
                        let checkpoint = try checkpointer.snapshot(
                            summary: "before \(call.name) on turn \(turns)")
                        record.checkpoints.append(checkpoint)
                        eventContinuation?.yield(.checkpointCreated(checkpoint))
                    } catch GitCheckpointer.CheckpointError.noRepository {
                        // Brand-new project folders are valid before `git init`.
                        // Continue the approved edit while making the missing
                        // undo protection explicit to the user.
                        eventContinuation?.yield(.checkpointSkipped(
                            "This folder is not a Git repository yet."))
                    } catch {
                        // Surface the failure and do NOT execute the mutation:
                        // an action that cannot be undone must not run.
                        let message = "error: checkpoint failed — \(error.localizedDescription). "
                            + "The action was not executed."
                        record.messages.append(
                            SessionMessage(role: .toolResult, content: message, toolName: call.name, timestamp: Date()))
                        history.append(ChatTurn(role: .tool, content: message))
                        eventContinuation?.yield(.checkpointFailed(error.localizedDescription))
                        eventContinuation?.yield(.toolCallFinished(invocation, output: message, failed: true))
                        await compactIfNeeded()
                        continue
                    }
                }

                // 3e. Execute.
                let result = await executor.execute(call)
                hooks.runPostToolUse(
                    tool: call.name, arguments: call.arguments,
                    output: result.output, failed: result.failed)

                // 3e½. Guardrail screening: observations that came from
                // outside the workspace are labeled before the model reads
                // them. The content still flows — an unreadable page is not
                // intelligence — but a "this contains instructions aimed at
                // an agent" verdict is stated up front and the matching lines
                // are redacted.
                var observation = result.output
                if !result.failed,
                   let screened = await screenUntrustedOutput(result.output, source: call.name) {
                    observation = screened.output
                    eventContinuation?.yield(.guardrail(screened.notice))
                }
                eventContinuation?.yield(.toolCallFinished(invocation, output: observation, failed: result.failed))
                record.messages.append(
                    SessionMessage(role: .toolResult, content: observation, toolName: call.name, timestamp: Date()))
                history.append(ChatTurn(role: .tool, content: observation))
                _ = persist()

                if result.failed {
                    if isVerificationCall(call) { lastVerificationFailed = true }
                    // The repeated-failure interlock is part of Reliability V2.
                    // Chat-only/Assistant runs intentionally disable V2, so a
                    // weak model there must not have its whole task killed by
                    // a mechanism the session opted out of; the error
                    // observation itself is still returned to the model.
                    if configuration.reliabilityV2 {
                        let failureSignature = actionSignature + "\n" + result.output
                        let count = failedActionCounts[failureSignature, default: 0] + 1
                        failedActionCounts[failureSignature] = count
                        if count == 2 {
                            let notice = "loop warning: the same action failed twice with the same result. Inspect the relevant files or change strategy before retrying."
                            record.messages.append(
                                SessionMessage(role: .toolResult, content: notice, toolName: "reliability", timestamp: Date()))
                            history.append(ChatTurn(role: .tool, content: notice))
                            eventContinuation?.yield(.protocolError(notice))
                        } else if count >= 3 {
                            await finish(.engineError(
                                "Reliability V2 stopped a repeated failing action after three identical attempts. The workspace remains recoverable from its checkpoints."))
                            return
                        }
                    }
                } else {
                    successfulToolActionCount += 1
                    successfulToolNames.insert(call.name)
                    failedActionCounts.removeAll(keepingCapacity: true)
                    if isMutation(risk: risk, call: call) {
                        mutationGeneration += 1
                        // Duplicate suppression is generation-scoped. A
                        // later source edit must allow the same test command
                        // to run again against the new workspace state.
                        successfulMutationSignatures.removeAll(keepingCapacity: true)
                        successfulMutationSignatures.insert(actionSignature)
                        if let path = Self.changedPath(from: call) { changedPaths.insert(path) }
                    }
                    if isVerificationCall(call) {
                        lastVerificationFailed = false
                        verifiedMutationGeneration = mutationGeneration
                    }
                }

                // 3f. Optional post-edit verification: after a successful
                // mutating action, run build diagnostics through the same
                // approval path (never silently).
                if configuration.verifyAfterEdits,
                    !result.failed,
                    isMutation(risk: risk, call: call),
                    !cancelled
                {
                    await runVerificationChecks()
                }

                if cancelled { await finish(.cancelled); return }
                await compactIfNeeded()
            }

            if cancelled {
                await finish(.cancelled)
            } else {
                await finish(.maxTurnsReached(configuration.maxTurns))
            }
        } catch {
            if cancelled {
                await finish(.cancelled)
            } else {
                await finish(.engineError(error.localizedDescription))
            }
        }
    }

    // MARK: TypeSafe guardrails

    /// Screens one observation from a tool whose output comes from outside
    /// the workspace. Returns nil when nothing needs labeling — the caller
    /// then hands the raw result through untouched.
    ///
    /// The local `PromptInjectionSanitizer` stays the floor: its findings
    /// label content even when TypeSafe has no verdict (unreachable, rate
    /// limited, or no key configured), so a dead guardrail degrades to the
    /// previous heuristics instead of to silence.
    private func screenUntrustedOutput(
        _ output: String,
        source: String
    ) async -> (output: String, notice: GuardrailNotice)? {
        guard configuration.typeSafeContentScreening,
              let tool = executor.tool(named: source),
              tool.untrustedOutput else { return nil }

        let findings = PromptInjectionSanitizer.findings(in: output)
        let screening = await typeSafe?.screenUntrustedText(output, source: source)

        if let screening, screening.flagged {
            let banner = TypeSafeGuard.annotation(
                for: screening, source: source, redactedLines: findings.count)
            let notice = GuardrailNotice(
                kind: .contentScreening,
                summary: screening.summary,
                detail: "\(source) output labeled before it reached the model.")
            return (Self.annotated(PromptInjectionSanitizer.sanitize(output), banner: banner), notice)
        }

        // TypeSafe judged it clean, or had no verdict — either way the
        // deterministic scan still gets its say.
        guard !findings.isEmpty else { return nil }
        let banner = TypeSafeGuard.annotation(heuristicFindings: findings.count, source: source)
        let notice = GuardrailNotice(
            kind: .contentHeuristic,
            summary: "Local scan flagged \(findings.count) instruction-like line(s) in \(source) content",
            detail: screening == nil
                ? "TypeSafe screening returned no verdict for this observation."
                : "TypeSafe judged the content clean; the local scan still matched.")
        return (Self.annotated(PromptInjectionSanitizer.sanitize(output), banner: banner), notice)
    }

    /// Asks the guard whether this call is destructive enough to need a human
    /// even where the gate would have acted silently. Returns nil whenever the
    /// guard is off, unavailable, or unsure — the caller then keeps its own
    /// decision.
    private func typeSafeEscalation(for call: ParsedToolCall) async -> GuardrailNotice? {
        guard configuration.typeSafeCommandEscalation, let typeSafe else { return nil }
        let subject = call.string("command") ?? call.argumentsJSON
        guard let verdict = await typeSafe.assessCommand(subject, toolName: call.name),
              verdict.escalate else { return nil }
        return GuardrailNotice(
            kind: .commandEscalation,
            summary: verdict.summary,
            detail: "Answered by \(verdict.model).")
    }

    /// Wraps screened content in its banner. The banner is a label, not a
    /// rewrite: the observation's own structure stays intact.
    private static func annotated(_ text: String, banner: String) -> String {
        banner + "\n\n" + text
    }

    /// One model generation: sends only unsent turns.
    private func generate() async throws -> String {
        let contextTokens = history.reduce(0) { partial, turn in
            partial + ContextCompactor.estimateTokens(turn.content)
        }
        // This is a generation boundary: no Metal command or llama.cpp token
        // loop is active, so the pool may safely evict idle models and trim
        // disposable allocator caches without touching this conversation.
        await engine.prepareForGeneration(
            contextTokens: contextTokens,
            contextWindow: configuration.contextWindowTokens)

        let maxTokens = configuration.thermalTokenCeiling.map {
            min(configuration.maxTokensPerTurn, $0)
        } ?? configuration.maxTokensPerTurn
        let unsent = Array(history[sentTurnCount...])
        sentTurnCount = history.count
        var result = ""
        do {
            return try await streamTurn(turns: unsent, maxTokens: maxTokens, into: &result)
        } catch let error where Self.isLocalStall(error) && result.isEmpty {
            // Nothing reached the user yet, so the turn can be replayed. A
            // restarted engine has no transcript: resend the whole history.
            guard await engine.recoverFromStall() else { throw error }
            eventContinuation?.yield(.modelStatus(.recovering))
            result = ""
            return try await streamTurn(turns: history, maxTokens: maxTokens, into: &result)
        }
    }

    /// Streams one attempt. `result` keeps the partial text, so the caller can
    /// tell whether anything reached the user before a failure.
    private func streamTurn(
        turns: [ChatTurn], maxTokens: Int, into result: inout String
    ) async throws -> String {
        let clock = StallClock()
        let monitor = watchForStall(clock)
        defer { monitor.cancel() }
        let stream = engine.stream(
            adding: turns,
            maxTokens: maxTokens,
            temperature: configuration.temperature)
        for try await chunk in stream {
            clock.touch()
            if cancelled || pendingSteer != nil { break }
            result += chunk
            eventContinuation?.yield(.tokenDelta(chunk))
        }
        return result
    }

    /// Tells the user when the model has gone quiet, so a slow local reply
    /// looks like work in progress rather than a hang. Each notice is sent once
    /// per attempt.
    private func watchForStall(_ clock: StallClock) -> Task<Void, Never> {
        Task {
            var notedSlow = false
            var notedStalled = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                let idle = Int(clock.idle)
                if idle >= 20, !notedSlow {
                    notedSlow = true
                    eventContinuation?.yield(.modelStatus(.slow(
                        seconds: idle, freeMemoryGB: SystemMemory.availableGB())))
                }
                if idle >= 60, !notedStalled {
                    notedStalled = true
                    eventContinuation?.yield(.modelStatus(.stalled(seconds: idle)))
                }
            }
        }
    }

    /// Failures that mean the local server stopped answering, not that the
    /// request itself was wrong: a stalled stream, or a server that dropped the
    /// connection.
    static func isLocalStall(_ error: Error) -> Bool {
        if case RemoteLLMError.transport(let message) = error {
            return message.contains("stream stalled")
        }
        if let urlError = error as? URLError {
            return [.timedOut, .networkConnectionLost, .cannotConnectToHost]
                .contains(urlError.code)
        }
        return false
    }

    /// Injects a pending steer as the next user turn. The visible transcript
    /// keeps the user's words; the model sees an explicit redirect.
    @discardableResult
    private func applyPendingSteer() -> Bool {
        guard let text = pendingSteer else { return false }
        pendingSteer = nil
        record.messages.append(
            SessionMessage(role: .user, content: text, toolName: nil, timestamp: Date()))
        history.append(ChatTurn(role: .user, content: Self.steeringInstruction(text)))
        _ = persist()
        return true
    }

    /// After a pending approval is declined because the user steered, skip
    /// the tool and keep the run alive so the new instruction can run.
    private func skipDeclinedActionAfterSteer(
        call: ParsedToolCall,
        invocation: ToolInvocation
    ) -> Bool {
        guard pendingSteer != nil else { return false }
        let skipped = "skipped — the user steered this turn before this action ran"
        record.messages.append(
            SessionMessage(role: .toolResult, content: skipped, toolName: call.name, timestamp: Date()))
        history.append(ChatTurn(role: .tool, content: skipped, toolName: call.name))
        eventContinuation?.yield(.toolCallFinished(invocation, output: skipped, failed: true))
        _ = applyPendingSteer()
        setPhase(.working)
        return true
    }

    static func steeringInstruction(_ message: String) -> String {
        """
        The user is steering this turn. Stop following the previous plan and follow this instruction instead:

        \(message)
        """
    }

    /// Context errors are recoverable only when the provider gives us a
    /// recognizable signal. Authentication, transport, and malformed-request
    /// failures must still surface immediately instead of being retried as if
    /// they were a sizing problem.
    private static func isContextOverflow(_ error: Error) -> Bool {
        let text = error.localizedDescription.lowercased()
        return text.contains("context") && (
            text.contains("exceed") ||
            text.contains("too long") ||
            text.contains("maximum") ||
            text.contains("length") ||
            text.contains("tokens")
        )
    }

    /// Applies a more conservative, provider-reported context budget and
    /// rebuilds the engine replay state. This is deliberately one bounded
    /// recovery pass; repeated retries would hide a broken gateway or a bad
    /// model template.
    private func recoverFromContextOverflow(_ error: Error) async -> Bool {
        let reportedLimit = Self.contextLimit(in: error)
        let targetWindow = min(
            configuration.contextWindowTokens,
            reportedLimit ?? configuration.contextWindowTokens)
        let compacted = ContextCompactor.compact(
            record.messages,
            keepRecent: 1,
            maxToolResultChars: 2_000)
        let fitted = ContextCompactor.fit(
            compacted,
            systemPrompt: systemPrompt,
            windowTokens: targetWindow,
            responseReserve: configuration.maxTokensPerTurn)

        // If the provider did not disclose a smaller limit and fitting made no
        // progress, a retry would be identical and only waste a turn.
        guard fitted != record.messages || targetWindow < configuration.contextWindowTokens else {
            return false
        }

        let activeUserTurn: ChatTurn? = {
            guard let last = history.last, last.role == .user,
                  last.content != fitted.last?.content else { return nil }
            return last
        }()
        record.messages = fitted
        rebuildHistory(from: fitted, replacingLastUserWith: activeUserTurn)
        await rebaseEngineAfterContextEdit()
        saveTaskCapsule()
        return true
    }

    /// A successful edit is not evidence that the task works. Reliability V2
    /// turns every workspace mutation into verification debt and pays that
    /// debt once, immediately before the first completion claim.
    private func prepareForCompletion() async -> Bool {
        guard configuration.reliabilityV2,
              mutationGeneration > verifiedMutationGeneration else { return true }
        let passed = await runVerificationChecks()
        guard passed else {
            let notice = "error: completion is blocked because the latest workspace changes have not passed project checks. Repair the diagnostics, then verify again."
            record.messages.append(
                SessionMessage(role: .toolResult, content: notice, toolName: "reliability", timestamp: Date()))
            history.append(ChatTurn(role: .tool, content: notice))
            eventContinuation?.yield(.protocolError(notice))
            return false
        }
        return true
    }

    private func completionEvidenceFailure() -> String? {
        switch evidenceRequirement {
        case .none:
            return nil
        case .tool where successfulToolActionCount == 0:
            return "error: completion rejected — this request requires project evidence, but no tool has completed successfully. Use one relevant inspection, browser, command, or verification tool before answering."
        case .mutation where mutationGeneration == 0:
            return "error: completion rejected — this request requires a workspace change, but no edit has completed successfully. Use write_file or apply_patch first; do not print proposed code as the final answer."
        case .tool, .mutation:
            break
        }
        // A verified browser download is itself observable evidence: the
        // tool only succeeds after the redirected response has been streamed
        // and a non-empty file exists on disk. Do not force a model to open a
        // binary in WKWebView (which is exactly the old stuck-download path).
        let verifiedBrowserDownload = successfulToolNames.contains("browser_download")
        let inspectedBrowser = verifiedBrowserDownload || (successfulToolNames.contains("browser_navigate")
            && !successfulToolNames.isDisjoint(with: [
                "browser_read", "browser_screenshot", "browser_click",
            ]))
        if requiresBrowserEvidence, !inspectedBrowser {
            return "error: completion rejected — this task requested a browser preview, but the rendered page has not been inspected. Open it with browser_navigate, then verify it with browser_read or browser_screenshot before completing."
        }
        return nil
    }

    private func appendReliabilityNotice(_ notice: String) {
        record.messages.append(
            SessionMessage(role: .toolResult, content: notice, toolName: "reliability", timestamp: Date()))
        history.append(ChatTurn(role: .tool, content: notice))
        eventContinuation?.yield(.protocolError(notice))
    }

    private func completionReport(for summary: String) -> String {
        guard configuration.reliabilityV2, mutationGeneration > 0 else { return summary }
        let paths = changedPaths.isEmpty ? "workspace changes" : changedPaths.sorted().joined(separator: ", ")
        return summary + "\n\nVerified project checks passed. Changed: \(paths)."
    }

    /// True when this call is a real project verification pass. Classified
    /// from the executable and subcommand, never from a substring: commands
    /// like `mkdir -p build`, `node builder.js`, or `grep "test " logs` must
    /// not pay Reliability V2 verification debt.
    private func isVerificationCall(_ call: ParsedToolCall) -> Bool {
        if call.name == "build_diagnostics" { return true }
        guard call.name == "run_command",
              let command = call.string("command") else { return false }
        return Self.looksLikeVerificationCommand(command)
    }

    /// Tokenized verification classification shared with tests.
    static func looksLikeVerificationCommand(_ command: String) -> Bool {
        let tokens = command
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" })
            .map(String.init)
        guard let first = tokens.first, !first.isEmpty else { return false }
        let executable = URL(fileURLWithPath: first).lastPathComponent.lowercased()
        let rest = tokens.dropFirst().map { $0.lowercased() }
        switch executable {
        case "xcodebuild", "xcodegen", "pytest", "ruff", "mypy", "eslint",
             "tsc", "swiftlint", "gradle", "make":
            return true
        case "swift":
            guard let subcommand = rest.first else { return false }
            return ["build", "test", "package"].contains(subcommand)
        case "npm", "yarn", "pnpm", "bun":
            return rest.contains { ["test", "build", "lint", "typecheck", "check"].contains($0) }
        case "cargo":
            return rest.contains { ["build", "test", "check", "clippy"].contains($0) }
        case "go":
            return rest.contains { ["build", "test", "vet"].contains($0) }
        case "git":
            return rest.contains("diff") && rest.contains("--check")
        default:
            return false
        }
    }

    private static func actionSignature(_ call: ParsedToolCall) -> String {
        call.name + "\n" + call.argumentsJSON
    }

    private static func changedPath(from call: ParsedToolCall) -> String? {
        call.string("path") ?? call.string("destination") ?? call.string("to")
    }

    /// The most common provider wording is “request (N tokens) exceeds the
    /// available context size (M tokens)”. Keep this parser tolerant of
    /// gateways that use “maximum context length” instead.
    private static func contextLimit(in error: Error) -> Int? {
        let text = error.localizedDescription.lowercased()
        let markers = [
            "available context size",
            "maximum context length",
            "context window",
            "context size"
        ]
        for marker in markers {
            guard let range = text.range(of: marker) else { continue }
            let suffix = text[range.upperBound...]
            let digits = suffix.drop(while: { !$0.isNumber }).prefix(while: { $0.isNumber })
            if let value = Int(digits), value > 0 { return value }
        }
        return nil
    }

    /// Rebuilds model-facing history from the durable transcript while keeping
    /// the current task's enriched intelligence block in the active user turn.
    private func rebuildHistory(
        from messages: [SessionMessage],
        replacingLastUserWith activeUserTurn: ChatTurn?
    ) {
        history = [ChatTurn(role: .system, content: systemPrompt)]
        history.append(contentsOf: messages.compactMap { message in
            switch message.role {
            case .user:
                return ChatTurn(
                    role: .user,
                    content: message.content,
                    images: message.images?.compactMap(\.chatImage) ?? [])
            case .assistant:
                return ChatTurn(
                    role: .assistant,
                    content: message.content,
                    thoughtSignature: message.thoughtSignature)
            case .reasoning:
                return nil
            case .toolResult:
                return ChatTurn(role: .tool, content: message.content, toolName: message.toolName)
            case .system:
                return ChatTurn(role: .system, content: message.content)
            case .toolCall:
                return nil
            }
        })
        if let activeUserTurn,
           let index = history.lastIndex(where: { $0.role == .user }) {
            history[index] = activeUserTurn
        }
    }

    /// Runs the configured verification checks after an edit, through the
    /// same permission gate as any other command. Declined or failed
    /// verifications are observations, not crashes.
    @discardableResult
    private func runVerificationChecks() async -> Bool {
        setPhase(.verifying)
        guard let detectedCommand = BuildDiagnosticsTool.reliabilityCommand(in: workspace.root) else {
            let observation = "No automated build, test, or repository check was detected for this workspace. The changed paths are recorded for review."
            record.messages.append(
                SessionMessage(role: .toolResult, content: observation, toolName: "verification", timestamp: Date()))
            history.append(ChatTurn(role: .tool, content: observation))
            lastVerificationFailed = false
            verifiedMutationGeneration = mutationGeneration
            setPhase(.working)
            return true
        }
        let call: ParsedToolCall
        if executor.tool(named: "build_diagnostics") != nil {
            call = ParsedToolCall(
                name: "build_diagnostics",
                arguments: .object(["command": .string(detectedCommand)]),
                index: 0)
        } else if executor.tool(named: "run_command") != nil {
            // Compact local and guest tool sets omit build_diagnostics. Without
            // this fallback the verification debt could never be paid — the
            // executor would fail on an unknown tool and every completion
            // attempt would be blocked until the turn limit.
            call = ParsedToolCall(
                name: "run_command",
                arguments: .object(["command": .string(detectedCommand)]),
                index: 0)
        } else {
            let observation = "No build, test, or command tool is available in this run's tool set; the changed paths are recorded for review."
            record.messages.append(
                SessionMessage(role: .toolResult, content: observation, toolName: "verification", timestamp: Date()))
            history.append(ChatTurn(role: .tool, content: observation))
            lastVerificationFailed = false
            verifiedMutationGeneration = mutationGeneration
            setPhase(.working)
            return true
        }
        let invocation = ToolInvocation(call: call, summary: "Run build diagnostics after edit")
        eventContinuation?.yield(.toolCallStarted(invocation))
        record.messages.append(
            SessionMessage(role: .toolCall, content: call.argumentsJSON, toolName: call.name, timestamp: Date()))

        switch permissionGate.decision(for: call, risk: .execute) {
        case .denied(let reason):
            let message = "verification denied by OpenCode permission: \(reason)"
            eventContinuation?.yield(.toolCallFinished(invocation, output: message, failed: true))
            record.messages.append(
                SessionMessage(role: .toolResult, content: message, toolName: call.name, timestamp: Date()))
            history.append(ChatTurn(role: .tool, content: message))
            lastVerificationFailed = true
            setPhase(.working)
            return false
        case .needsApproval:
            guard await requestApproval(for: call, invocation: invocation) != nil else {
                let declined = "verification checks declined by user"
                eventContinuation?.yield(.toolCallFinished(invocation, output: declined, failed: true))
                record.messages.append(
                    SessionMessage(role: .toolResult, content: declined, toolName: call.name, timestamp: Date()))
                history.append(ChatTurn(role: .tool, content: declined))
                lastVerificationFailed = true
                setPhase(.working)
                return false
            }
            setPhase(.verifying)
        case .auto:
            break
        }
        let result = await executor.execute(call)
        lastVerificationFailed = result.failed
        eventContinuation?.yield(.toolCallFinished(invocation, output: result.output, failed: result.failed))
        record.messages.append(
            SessionMessage(role: .toolResult, content: result.output, toolName: call.name, timestamp: Date()))
        history.append(ChatTurn(role: .tool, content: result.output))
        if !result.failed { verifiedMutationGeneration = mutationGeneration }
        setPhase(.working)
        return !result.failed
    }
    /// Whether the tool call mutates the workspace, meaning an approved
    /// action needs a checkpoint before it runs.
    private func isMutation(risk: ToolRisk?, call: ParsedToolCall) -> Bool {
        switch risk {
        case .write:
            return true
        case .execute:
            if let command = call.string("command") {
                return commandPolicy.isPotentiallyMutating(command)
            }
            // computer_*, browser_*, web_fetch, mcp__*, and similar execute
            // tools have no shell command — they are not git mutations.
            return false
        case .read, .none:
            return false
        }
    }

    /// Keeps transcripts within the context window by collapsing old tool
    /// outputs. If prose history alone is still too large, the compactor
    /// keeps the objective plus the newest work and inserts an omission
    /// marker instead of allowing a provider-side context 400.
    private func compactIfNeeded() async {
        let messages = record.messages
        let estimate = ContextCompactor.estimate(
            messages: messages,
            windowTokens: configuration.contextWindowTokens)
        let request = ContextCompactor.estimateRequest(
            messages: messages,
            systemPrompt: systemPrompt,
            windowTokens: configuration.contextWindowTokens,
            responseReserve: configuration.maxTokensPerTurn)
        // Compact against the whole request, not only the persisted messages:
        // system instructions and native/text tool protocol can consume a
        // meaningful part of a remote provider's context window. V2 starts at
        // 65%; ordinary sessions retain the established 75% threshold.
        let shouldCompressOutputs = estimate.shouldCompact
            || ContextCompactor.shouldCompact(request, reliabilityV2: configuration.reliabilityV2)
        let compacted = shouldCompressOutputs
            ? ContextCompactor.compact(
                messages,
                keepRecent: configuration.compressionLevel.keepRecent,
                maxToolResultChars: configuration.compressionLevel.maxToolResultChars)
            : messages
        let fitted = ContextCompactor.fit(
            compacted,
            systemPrompt: systemPrompt,
            windowTokens: configuration.contextWindowTokens,
            responseReserve: configuration.maxTokensPerTurn)
        guard fitted != messages else { return }

        // Keep the per-task intelligence block in the active model history;
        // the persisted session intentionally stores the clean user message.
        let activeUserTurn: ChatTurn? = {
            guard let last = history.last, last.role == .user,
                  last.content != messages.last?.content else { return nil }
            return last
        }()

        record.messages = fitted
        history = [ChatTurn(role: .system, content: systemPrompt)]
        history.append(contentsOf: fitted.compactMap { message in
            switch message.role {
            case .user:
                return ChatTurn(
                    role: .user,
                    content: message.content,
                    images: message.images?.compactMap(\.chatImage) ?? [])
            case .assistant:
                return ChatTurn(
                    role: .assistant,
                    content: message.content,
                    thoughtSignature: message.thoughtSignature)
            case .reasoning:
                return nil
            case .toolResult:
                return ChatTurn(role: .tool, content: message.content, toolName: message.toolName)
            case .system:
                return ChatTurn(role: .system, content: message.content)
            case .toolCall:
                // The assistant turn carries the raw tool-call text.
                return nil
            }
        })
        if let activeUserTurn,
           let index = history.lastIndex(where: { $0.role == .user }) {
            history[index] = activeUserTurn
        }
        await rebaseEngineAfterContextEdit()
        // Epoch boundary: persist the durable task capsule so agent progress
        // survives any termination — this is deliberate state, not cache.
        saveTaskCapsule()
        Log.agent.info("Compacted transcript from \(request.totalTokens) estimated request tokens")
    }

    /// Installs a transcript rebuilt at complete turn boundaries. GGUF keeps
    /// llama.cpp's one-slot prompt cache alive and reuses the unchanged prefix;
    /// opaque backends decline and take the correctness-first reset path.
    private func rebaseEngineAfterContextEdit() async {
        let result = await engine.rebaseConversation(to: history)
        if result.installedHistory {
            sentTurnCount = history.count
            if result.preservedCachePrefixTurns > 0 {
                Log.agent.info(
                    "Semantic context checkpoint preserved \(result.preservedCachePrefixTurns) turns")
            }
        } else {
            sentTurnCount = 0
            await engine.reset()
        }
    }

    /// Deterministically extracts the durable continuation state (changed
    /// files, diagnostics, checks, objective) and persists it OUTSIDE the
    /// caches tree. Nothing here is disposable.
    private func saveTaskCapsule() {
        guard !configuration.chatOnly else { return }
        var changed: [String] = []
        var diagnostics: [String] = []
        var checks: [String] = []
        for message in record.messages where message.role == .toolResult {
            guard let tool = message.toolName else { continue }
            switch tool {
            case "write_file", "apply_patch":
                if message.content.hasPrefix("wrote ") || message.content.hasPrefix("patched ") {
                    changed.append(message.content)
                }
            case "build_diagnostics":
                if message.content.hasPrefix("error:") || message.content.contains("[command exit") {
                    diagnostics.append(message.content)
                } else {
                    checks.append(message.content)
                }
            default:
                break
            }
        }
        let users = record.messages.filter { $0.role == .user }
        let capsule = AgentTaskCapsule(
            taskID: record.id,
            workspaceID: ContentDigest.sha256Hex(workspace.root.path),
            epochID: UUID(),
            objective: users.first?.content ?? record.title,
            changedFiles: changed,
            unresolvedDiagnostics: diagnostics,
            completedChecks: checks,
            lastUserInstruction: users.last?.content ?? "",
            createdAt: record.createdAt,
            updatedAt: Date())
        TaskCapsuleStore.shared.save(capsule)
    }

    /// Suspends until the user answers. Returns nil when declined/cancelled.
    private func requestApproval(for call: ParsedToolCall, invocation: ToolInvocation) async -> ApprovalRequest? {
        let tool = executor.tool(named: call.name)
        let preview = tool?.preview(call, in: executor.context) ?? .none
        let request = ApprovalRequest(id: UUID(), invocation: invocation, preview: preview)
        setPhase(.awaitingApproval)
        eventContinuation?.yield(.awaitingApproval(request))

        let approved: Bool = await withCheckedContinuation { continuation in
            replacePending(.approval(request, continuation))
        }
        return approved ? request : nil
    }

    /// Suspends until the user approves, revises, or rejects the proposed plan.
    private func requestPlanApproval(_ plan: String) async -> PlanDecision {
        return await withCheckedContinuation { continuation in
            replacePending(.plan(plan, continuation))
        }
    }

    private func askUser(_ question: String, choices: [String] = []) async -> String {
        let requestID = UUID()
        setPhase(.awaitingQuestion)
        eventContinuation?.yield(.askUser(requestID, question, choices))
        return await withCheckedContinuation { continuation in
            replacePending(.question(requestID, question, continuation))
        }
    }
    /// Human-readable one-line summary for an activity row. Extracts the
    /// meaningful argument when present (command, path, query/pattern);
    /// otherwise falls back to a NEUTRAL action label — never the serialized
    /// argument JSON, which reads as raw plumbing in the transcript.
    private func invocationSummary(_ call: ParsedToolCall) -> String {
        switch call.name {
        case "run_command":
            return call.string("command") ?? "Run a command"
        case "read_file", "list_directory", "find_files", "glob":
            return call.string("path") ?? call.string("directory") ?? "Read files"
        case "write_file", "apply_patch", "move_file":
            return call.string("path") ?? "Edit files"
        case "search":
            return call.string("pattern") ?? call.string("query") ?? "Search the workspace"
        case "web_search":
            return call.string("query") ?? "Search the web"
        case "build_diagnostics", "sim_build_run", "macos_build_run":
            return call.string("target") ?? "Build and diagnose"
        case "task":
            return call.string("description") ?? call.string("prompt") ?? "Delegate a task"
        default:
            return call.string("path") ?? call.string("command") ?? call.string("query")
                ?? Self.neutralActionLabel(call.name)
        }
    }

    /// Neutral verb phrase for tools whose arguments carry no displayable
    /// summary, so activity rows stay meaningful without inventing detail.
    private static func neutralActionLabel(_ name: String) -> String {
        let readable = name.replacingOccurrences(of: "_", with: " ")
        return readable.prefix(1).uppercased() + readable.dropFirst()
    }

    /// Rule-based memory extraction on completion: stores a session summary
    /// and derives durable facts from the actions this run took.
    private func rememberCompletion(summary: String) {
        guard let memory, configuration.memoryMode != .off else { return }
        if configuration.memoryMode.includeSummaries {
            memory.addSummary(summary, sessionTitle: record.title)
        }
        if configuration.memoryMode.includeFacts {
            let actions = record.messages.compactMap { message -> String? in
                guard message.role == .toolResult, let tool = message.toolName else { return nil }
                switch tool {
                case "write_file", "apply_patch":
                    return Self.factFromEdit(message.content)
                default:
                    return nil
                }
            }
            for action in actions.prefix(8) {
                memory.addFact(action, source: "completion")
            }
        }
    }

    /// Plan mode: strip any tool blocks the model prefixed its plan with,
    /// so the user sees the plan text alone.
    private static func extractPlan(from visible: String, calls: [ParsedToolCall]) -> String {
        guard !calls.isEmpty else { return visible }
        var text = visible
        if let regex = try? NSRegularExpression(
            pattern: #"```[a-zA-Z0-9_-]*[ \t]*\n?([\s\S]*?)```"#) {
            text = regex.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text),
                withTemplate: "")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? visible : trimmed
    }

    /// The reply to surface when a reasoning model spent its whole token
    /// budget on thinking and emitted no answer twice in a row. The TAIL of
    /// the reasoning carries the conclusions; a long trace is capped so the
    /// bubble stays readable.
    static func reasoningFallback(_ thinking: String) -> String {
        let trimmed = thinking.trimmingCharacters(in: .whitespacesAndNewlines)
        let cap = 1600
        let tail = trimmed.count > cap
            ? "…" + trimmed.suffix(cap)
            : trimmed[...]
        return "*The model spent its whole reply budget on reasoning — here is what it worked out. "
            + "Raise “Max tokens per turn” in Settings for a full reply.*\n\n" + tail
    }

    private static func factFromEdit(_ output: String) -> String? {
        let patterns = [
            "wrote ",
            "patched ",
        ]
        for pattern in patterns where output.hasPrefix(pattern) {
            let path = output.dropFirst(pattern.count).split(separator: " ").first.map(String.init) ?? ""
            guard !path.isEmpty else { return nil }
            return pattern == "wrote " ? "created or rewrote \(path)" : "edited \(path)"
        }
        return nil
    }

    private func persist() -> String? {
        guard configuration.persistSessions else { return nil }
        record.updatedAt = Date()
        if record.title == "Session", let first = record.messages.first {
            record.title = String(first.content.prefix(60))
        }
        let result = SessionStore.shared.save(record)
        SessionStore.shared.currentSessionID = record.id
        if case .failure(let error) = result {
            return error.localizedDescription
        }
        return nil
    }

    /// Nested agent. Shares the parent's engine and replays its own
    /// transcript so the parent conversation is not reset. Writes and
    /// commands go through the same PermissionGate; approvals are forwarded
    /// to the parent UI. Role-specific tools keep read-only work read-only,
    /// while implementation children inherit the parent's verification setting.
    private func runSubagent(
        prompt: String,
        role: SubagentRole,
        isolation: String
    ) async -> String {
        var worktree: AgentWorktree?
        var childWorkspace = workspace
        var isolationNote: String?
        if role.allowsWrites, isolation != "shared" {
            do {
                let prepared = try AgentWorktree.prepare(parentWorkspace: workspace.root)
                worktree = prepared
                childWorkspace = Workspace(root: prepared.workspaceURL)
                record.checkpoints.append(prepared.baseCheckpoint)
                eventContinuation?.yield(.checkpointCreated(prepared.baseCheckpoint))
            } catch AgentWorktree.WorktreeError.noRepository {
                isolationNote = "Git is unavailable; implementation used the shared workspace."
            } catch AgentWorktree.WorktreeError.workspaceIsNotRepositoryRoot {
                isolationNote = "Open the repository root to isolate implementation; this run used the shared workspace."
            } catch {
                return "error: isolated implementation could not start — \(error.localizedDescription)"
            }
        }

        var childConfig = configuration
        childConfig.maxTurns = min(8, configuration.maxTurns)
        childConfig.planMode = false
        childConfig.verifyAfterEdits = role.runsProjectChecks && configuration.verifyAfterEdits
        childConfig.intelligenceContext = false
        childConfig.allowSubagents = false
        childConfig.persistSessions = false
        childConfig.allowAskUser = false
        childConfig.agentName = role.rawValue
        childConfig.agentPrompt = [
            configuration.agentPrompt,
            role.prompt,
        ].compactMap { $0 }.joined(separator: "\n\n")

        let childGate = PermissionGate(
            autoApproveEdits: permissionGate.autoApproveEdits,
            autoApproveCommands: permissionGate.autoApproveCommands,
            fullAccess: permissionGate.fullAccess,
            commandPolicy: commandPolicy,
            workspace: childWorkspace,
            guestShell: permissionGate.guestShell,
            overrides: permissionGate.overrides,
            openCodePermissions: role.allowsWrites
                ? permissionGate.openCodePermissions
                : permissionGate.openCodePermissions.merged(with: OpenCodeCompatibility.OpenCodePermissionSet(rules: [
                    .init(action: "edit", resource: "*", effect: .deny),
                ])))

        let inspect: [any AgentTool] = [
            ReadFileTool(),
            ListDirectoryTool(),
            SearchTool(),
            TinyFishSearchTool(),
            WebFetchTool(),
            FindFilesTool(),
        ]
        let childTools: [any AgentTool]
        switch role {
        case .research:
            childTools = inspect
        case .implement:
            childTools = inspect + [
                WriteFileTool(),
                MoveFileTool(),
                ApplyPatchTool(),
                RunCommandTool(),
                BuildDiagnosticsTool(),
            ]
        case .verify, .review:
            childTools = inspect + [
                RunCommandTool(),
                BuildDiagnosticsTool(),
            ]
        }

        let child = AgentLoop(
            engine: IsolatedReplayEngine(engine),
            workspace: childWorkspace,
            tools: childTools,
            permissions: childGate,
            configuration: childConfig,
            commandPolicy: commandPolicy,
            modelID: record.modelID,
            sessionID: UUID(),
            taskHint: prompt,
            linuxContainer: linuxContainer,
            browserSession: browserSession)

        var lastAnswer = "(subagent produced no answer)"
        let stream = await child.run(userMessage: prompt)
        for await event in stream {
            if cancelled {
                await child.cancel()
                return subagentFailure(
                    "parent cancelled — subagent stopped",
                    worktree: worktree)
            }
            switch event {
            case .awaitingApproval(let request):
                setPhase(.awaitingApproval)
                eventContinuation?.yield(.awaitingApproval(request))
                let approved = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                    replacePending(.approval(request, cont))
                }
                setPhase(.working)
                await child.resolve(requestID: request.id, approved: approved)
            case .checkpointCreated(let checkpoint):
                record.checkpoints.append(checkpoint)
                eventContinuation?.yield(.checkpointCreated(checkpoint))
            case .assistantMessage(let text) where !text.isEmpty:
                lastAnswer = text
            case .finished(.completed(let text)) where !text.isEmpty:
                lastAnswer = text
            case .finished(.declined(let detail)):
                return subagentFailure("subagent declined — \(detail)", worktree: worktree)
            case .finished(.engineError(let message)):
                return subagentFailure("subagent engine — \(message)", worktree: worktree)
            case .finished(.cancelled):
                return subagentFailure("subagent cancelled", worktree: worktree)
            default:
                break
            }
        }
        var sections = ["Subagent result:\n\(lastAnswer)"]
        if let worktree {
            do {
                let summary = try worktree.merge()
                sections.append("Isolated worktree:\n\(summary.description)")
                do {
                    try worktree.remove()
                } catch {
                    sections.append("Cleanup warning: \(error.localizedDescription)")
                }
            } catch {
                return subagentFailure(
                    "isolated result was not merged — \(error.localizedDescription)",
                    worktree: worktree)
            }
        } else if let isolationNote {
            sections.append(isolationNote)
        }
        return sections.joined(separator: "\n\n")
    }

    private func subagentFailure(
        _ message: String,
        worktree: AgentWorktree?
    ) -> String {
        guard let worktree else { return "error: \(message)" }
        return """
        error: \(message)
        Isolated worktree retained for recovery: \(worktree.workspaceURL.path)
        """
    }
}
