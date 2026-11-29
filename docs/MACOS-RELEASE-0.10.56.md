# Vamp Assistant 0.10.56 (135)

Notarized follow-up to the 0.10.55 website preview. It runs Ternary Bonsai 2.5 on the Prism b12220 runtime with Metal MTP and fixes Prism routing and the per-turn prompt-cache miss. The iOS companion is unchanged.

## Changes

- Prism runtime pin moves to `prism-b12220-41c86f7` (sha256 `0281adb71a1d4000181aa3e9a0acbfec4189b1dc67dfb8091847b1c42aa0b10d`), bundled with upstream `llama-b12110`.
- Ternary Bonsai 2.5 (PQ2_0) launches with draft MTP, hybrid KV checkpoints and the Metal kernel environment, and has its own catalog entry.
- The GGUF header window grows from 4 MB to 32 MB. Bonsai 2.5 keeps `general.file_type` at 10.56 MiB, so it was being routed to stock llama.cpp.
- The request encoder emits tool schemas with stable key order, which fixes the per-turn prompt-cache miss.
- Code blocks keep a monospace font and their indentation. GGUF downloads filter by quant. Mac16,10 is identified as a Mac mini.

## Distribution verification

- arm64 Release archive with bundled runtimes, signed with Developer ID Application for team `PUH4GMFV56`, hardened runtime, secure timestamp, no debugger entitlement.
- Apple notarization accepted with zero issues. Submission `cdfc3b2e-8d76-4974-b35a-9bd5b8a69604`. The ticket is stapled.
- The exported app and the app extracted from the public ZIP both pass deep strict signature checks, stapled-ticket validation and Gatekeeper (`Notarized Developer ID`).
- Sparkle 2.10.0 signs with the existing `vamp-assistant` Keychain account; its public key matches the app's `SUPublicEDKey`. The new feed and archive signatures verify, and the 0.10.54 and 0.10.53 items remain in the feed.
- Public archive: `Vamp-Assistant-0.10.56-build-135-public.zip`, 42,132,207 bytes.
- SHA-256: `98cc22e81bac4fbbcafbee726cde8498fc9c1cdab9ddea27fdce1f8f1bb62f15`.
- macOS unit checks: 1,144 tests, 51 existing skips, zero failures. The iOS companion suite was not run; no iOS files changed.

## Publication

[Release v0.10.56](https://github.com/Mesutcydev/vamp-assistant/releases/tag/v0.10.56) provides the ZIP and checksum. The signed feed is published at the existing GitHub Pages URL. Users of 0.10.53 and 0.10.54 receive it through Sparkle. The 0.10.55 website preview was not notarized and needs one manual install of this build.
