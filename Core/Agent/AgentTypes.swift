import Foundation

/// Explicit task state machine for the agent loop. The UI can render a
/// current-phase indicator instead of inferring state from events.
enum AgentPhase: String, Sendable, Equatable {
    case idle
    case planning
    case awaitingPlanApproval
    case working
    case awaitingApproval
    case awaitingQuestion
    case verifying
    case finished
}
/// A TypeSafe (System One) guardrail verdict the loop acted on. Emitted so
/// the transcript can show WHY an observation was labeled or why an action
/// asked for approval — the guard never acts silently.
struct GuardrailNotice: Sendable, Equatable {
    enum Kind: String, Sendable, Equatable {
        /// TypeSafe screened content from outside the workspace.
        case contentScreening
        /// TypeSafe was configured but had no verdict; the local heuristic
        /// scan labeled the content instead.
        case contentHeuristic
        /// A would-be auto-approved action was escalated to an approval card.
        case commandEscalation
    }

    let kind: Kind
    let summary: String
    let detail: String
}

/// What the UI needs to know while a local model is slow, stalled or restarting.
enum LocalModelStatus: Sendable, Equatable {
    /// No output for `seconds`; `freeMemoryGB` explains a slow disk-backed model.
    case slow(seconds: Int, freeMemoryGB: Double?)
    /// Still no output after `seconds`; the app restarts the model if this continues.
    case stalled(seconds: Int)
    /// The model is being restarted and this turn is replayed once.
    case recovering
}

/// Events the agent loop emits to the UI. The UI reacts; it never drives the
/// loop's internals.
enum AgentEvent: Sendable, Equatable {
    case taskStarted
    case tokenDelta(String)
    /// Complete assistant message with `<think>` blocks stripped.
    case assistantMessage(String)
    case toolCallStarted(ToolInvocation)
    case awaitingApproval(ApprovalRequest)
    case toolCallFinished(ToolInvocation, output: String, failed: Bool)
    case askUser(UUID, String, [String])
    case checkpointCreated(SessionCheckpoint)
    /// Checkpointing is unavailable for this workspace (for example, a fresh
    /// folder without Git). The approved mutation still executes, but undo is
    /// unavailable until the workspace becomes a repository.
    case checkpointSkipped(String)
    /// The checkpoint could not be taken before an approved mutation; the
    /// mutation was NOT executed.
    case checkpointFailed(String)
    /// Durable session persistence failed. The in-memory record remains
    /// retryable, but the user must be told that this conversation is not yet
    /// safely stored on disk.
    case persistenceFailed(String)
    /// The model violated the tool protocol (e.g. multiple calls per reply);
    /// the observation was fed back and the loop continues.
    case protocolError(String)
    /// A TypeSafe guardrail verdict (content screening / command escalation).
    case guardrail(GuardrailNotice)
    /// Chain-of-thought extracted from the raw generation (shown only when
    /// the user enables reasoning).
    case reasoning(String)
    /// Plan mode: the model's plan, awaiting user approval.
    case planProposed(String)
    /// The task state machine advanced.
    case phaseChanged(AgentPhase)
    /// A local model is slow, stalled, or being restarted for this turn.
    case modelStatus(LocalModelStatus)
    /// The user redirected the current turn. The loop keeps running with this
    /// instruction as the next user message.
    case userSteered(String)
    case finished(AgentFinish)
}

enum AgentFinish: Sendable, Equatable {
    case completed(String)
    case maxTurnsReached(Int)
    case declined(String)
    case cancelled
    case engineError(String)

    var isFailure: Bool {
        switch self {
        case .completed: false
        default: true
        }
    }

    /// Stable label for Stop hooks — case name only, no user prose.
    var hookReason: String {
        switch self {
        case .completed: "completed"
        case .maxTurnsReached: "max_turns"
        case .declined: "declined"
        case .cancelled: "cancelled"
        case .engineError: "engine_error"
        }
    }
}

/// One tool invocation as shown in the transcript.
struct ToolInvocation: Sendable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let argumentsJSON: String
    let summary: String

    init(id: UUID = UUID(), name: String, argumentsJSON: String, summary: String) {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
        self.summary = summary
    }

    init(call: ParsedToolCall, summary: String) {
        self.init(
            name: call.name,
            argumentsJSON: call.argumentsJSON,
            summary: summary)
    }
}

/// What the permission gate needs to show the user before a risky action.
struct ApprovalRequest: Sendable, Identifiable, Equatable {
    let id: UUID
    let invocation: ToolInvocation
    let preview: ApprovalPreview
}

/// A user's answer to a proposed plan.
enum PlanDecision: Sendable, Equatable {
    case approve
    case revise(String)
    case cancel
}

/// Pending interactive requests the loop is suspended on.
enum PendingRequest {
    case approval(ApprovalRequest, CheckedContinuation<Bool, Never>)
    case question(UUID, String, CheckedContinuation<String, Never>)
    case plan(String, CheckedContinuation<PlanDecision, Never>)
}
