import Foundation

/// Conservative shell policy. Auto-approval is intentionally limited to exact
/// executable forms; arbitrary shell text remains approval-gated. Enabling
/// auto-approve admits ONLY commands this policy marks safe — it is a
/// safe-command policy, never a blanket shell bypass.
struct CommandPolicy: Sendable {
    struct Decision: Sendable, Equatable {
        let safeForAutoApproval: Bool
        let reason: String?
    }

    /// Executables whose *exact* invocation can be auto-approved when the user
    /// enables safe auto-approve. Everything else requires an approval card.
    private let allowedExecutables: Set<String> = [
        "swift", "xcodebuild", "xcodegen", "ls", "pwd", "wc", "file",
        "git", "rg", "grep", "find", "cat", "head", "tail",
    ]

    /// git subcommands that are inspections, not mutations or remotes.
    private static let readOnlyGit: Set<String> = [
        "status", "diff", "log", "show", "branch", "ls-files",
        "rev-parse", "cat-file", "help", "--version",
    ]

    /// find predicates that write or execute.
    private static let mutatingFind: Set<String> = [
        "-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprint0", "-fprintf", "-fls",
    ]

    /// git branch flags that mutate or rename refs rather than list them.
    private static let mutatingGitBranchFlags: Set<String> = [
        "-d", "-D", "-m", "-M", "-c", "-C", "-f", "--force",
        "--delete", "--move", "--copy", "--edit-description",
        "--set-upstream-to", "--unset-upstream",
    ]

    /// git flags that override repository configuration or execute external helpers.
    private static let dangerousGitFlags: Set<String> = [
        "-c", "--config-env", "--exec-path", "--git-dir", "--work-tree", "--ext-diff",
    ]

    /// rg flags that execute arbitrary external binaries.
    private static let dangerousRipgrepFlags: Set<String> = [
        "--pre", "--pre-glob", "--hostname-bin",
    ]

    /// swift subcommands/flags that execute arbitrary user code directly.
    private static let dangerousSwiftTokens: Set<String> = [
        "-e", "--eval", "run", "repl",
    ]

    /// Shell syntax that is never auto-approved: separators, substitution,
    /// redirections, backgrounding, heredocs, and newline-separated commands.
    private static let forbiddenTokens: [(String, String)] = [
        (";", "semicolons"), ("&&", "&&"), ("||", "||"), ("|", "pipes"),
        (">", "redirection"), ("<", "redirection"), ("$(", "command substitution"),
        ("=(", "process substitution"), ("(", "subshell"), (")", "subshell"),
        ("`", "backticks"), (String("\n"), "newlines"), (String("\r"), "carriage returns"),
        ("&", "backgrounding"), ("$", "expansion"), ("{", "brace expansion"),
        ("}", "brace expansion"), ("#", "comments"), ("~", "home paths"),
    ]

    func evaluate(_ command: String, workspace: Workspace) -> Decision {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Decision(safeForAutoApproval: false, reason: "empty command") }

        for (token, label) in Self.forbiddenTokens where trimmed.contains(token) {
            return Decision(safeForAutoApproval: false, reason: "shell operator '\(label)' is not auto-approved")
        }

        // Exact-token splitting: `ls-malicious` must never match `ls`.
        let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let executable = parts.first else {
            return Decision(safeForAutoApproval: false, reason: "missing executable")
        }
        let executableName = URL(fileURLWithPath: executable).lastPathComponent
        guard executable == executableName,
              !executable.contains("/"),
              !executable.contains("\\") else {
            return Decision(safeForAutoApproval: false, reason: "executable path requires approval")
        }
        guard allowedExecutables.contains(executableName) else {
            return Decision(safeForAutoApproval: false, reason: "executable '\(executableName)' requires approval")
        }

        let arguments = Array(parts.dropFirst())
        if executableName == "git" {
            guard let subcommand = arguments.first, Self.readOnlyGit.contains(subcommand) else {
                return Decision(safeForAutoApproval: false, reason: "git subcommand requires approval")
            }
            if arguments.contains(where: { arg in
                Self.dangerousGitFlags.contains(arg)
                    || Self.dangerousGitFlags.contains(where: { arg.hasPrefix("\($0)=") })
            }) {
                return Decision(safeForAutoApproval: false, reason: "git configuration or helper flag requires approval")
            }
            if subcommand == "branch" {
                let branchArgs = Array(arguments.dropFirst())
                let hasMutatingFlag = branchArgs.contains(where: { arg in
                    Self.mutatingGitBranchFlags.contains(arg)
                        || arg.hasPrefix("--set-upstream-to=")
                })
                let hasPositionalRef = branchArgs.contains(where: { !$0.hasPrefix("-") })
                if hasMutatingFlag || hasPositionalRef {
                    return Decision(safeForAutoApproval: false, reason: "mutating git branch invocation requires approval")
                }
            }
        }
        if executableName == "find", arguments.contains(where: { Self.mutatingFind.contains($0) }) {
            return Decision(safeForAutoApproval: false, reason: "find mutation flag requires approval")
        }
        if executableName == "rg", arguments.contains(where: { arg in
            Self.dangerousRipgrepFlags.contains(arg)
                || Self.dangerousRipgrepFlags.contains(where: { arg.hasPrefix("\($0)=") })
        }) {
            return Decision(safeForAutoApproval: false, reason: "ripgrep preprocessor flag requires approval")
        }
        if executableName == "swift", arguments.contains(where: { Self.dangerousSwiftTokens.contains($0) }) {
            return Decision(safeForAutoApproval: false, reason: "direct swift execution requires approval")
        }

        // Path arguments must resolve inside the workspace — absolute paths,
        // relative traversals (`../`), dot paths, and any path-looking token.
        // Quotes and backslashes are removed by the shell before the path
        // reaches the command, so validate the unquoted token: otherwise
        // `cat "/etc/passwd"` looks like a relative in-workspace path while
        // reading an absolute one. Escapes are refused outright — decoding
        // them by hand is how validation drifts from the shell.
        for argument in arguments {
            if argument.contains("\\") {
                return Decision(safeForAutoApproval: false, reason: "escaped characters are not auto-approved")
            }
            let unquoted = argument
                .replacingOccurrences(of: "'", with: "")
                .replacingOccurrences(of: "\"", with: "")
            let looksLikePath = unquoted.hasPrefix("/") || unquoted.hasPrefix("./")
                || unquoted == "." || unquoted == ".." || unquoted.contains("/")
            if looksLikePath {
                guard (try? workspace.resolve(unquoted, access: .read)) != nil else {
                    return Decision(safeForAutoApproval: false, reason: "path is outside the workspace")
                }
            }
        }

        return Decision(safeForAutoApproval: true, reason: nil)
    }

    /// Whether a command can mutate the workspace — used to decide whether a
    /// checkpoint must precede it. Read-only inspections return false;
    /// anything unknown or ambiguous is treated as potentially mutating.
    func isPotentiallyMutating(_ command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        // Any shell chaining, redirection, or substitution can run arbitrary
        // mutations after a benign prefix like `ls; rm -rf .`.
        for (token, _) in Self.forbiddenTokens where trimmed.contains(token) {
            return true
        }
        let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let executable = parts.first else { return false }
        let name = URL(fileURLWithPath: executable).lastPathComponent
        let arguments = Array(parts.dropFirst())
        switch name {
        case "ls", "pwd", "wc", "file", "grep", "cat", "head", "tail":
            return false
        case "rg":
            return arguments.contains(where: { arg in
                Self.dangerousRipgrepFlags.contains(arg)
                    || Self.dangerousRipgrepFlags.contains(where: { arg.hasPrefix("\($0)=") })
            })
        case "find":
            return arguments.contains(where: { Self.mutatingFind.contains($0) })
        case "git":
            guard let subcommand = arguments.first else { return true }
            if !Self.readOnlyGit.contains(subcommand) { return true }
            if subcommand == "branch" {
                let branchArgs = Array(arguments.dropFirst())
                return branchArgs.contains(where: {
                    Self.mutatingGitBranchFlags.contains($0) || !$0.hasPrefix("-")
                })
            }
            return false
        case "swift", "xcodebuild", "xcodegen":
            // Toolchain commands write build artifacts inside the workspace.
            return true
        default:
            return true
        }
    }
}