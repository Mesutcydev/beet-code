# Vamp Assistant 0.10.58 (137)

A performance fix for 0.10.57. The app no longer works the Mac while it sits idle. The inference runtimes and the iOS companion are unchanged from 0.10.57.

## Fixes

- **Idle CPU.** With no model loaded and nothing running, 0.10.57 used about 36 % CPU with the chat deck open and 14 % without it, and could make the whole Mac feel slow. Three animations never stopped, so the window redrew at 120 Hz:
  - The start screen's sparkle breathed forever. Its animation also leaked into the transition around the start screen, so scale, opacity and blur re-rendered every frame. The sparkle is now still.
  - A sheen crossed every glass panel for 5 s of each 13 s, forever, even while the window was inactive. It is removed.
  - The model dot at the foot of the deck pulsed for as long as a model was loaded. It now pulses only while a model loads.
- Measured on the Release build with the window in front: 36 % to 2.9 % CPU with the deck open, 13.6 % to 1.9 % without it. Idle wakeups dropped from thousands to about a dozen per sample.
- **Background threads.** The local API server, each MCP server connection and the Codex app server held a Swift concurrency thread in a blocking read or accept for as long as they ran. The pool has one such thread per core, so a few MCP servers could stall unrelated work. They now wait on GCD threads instead.
- Memory: a leaks check of a running 0.10.57 found 32 bytes in two blocks, so no leak needed fixing.

## Distribution verification

- arm64 Release archive with bundled runtimes, signed with Developer ID Application for team `PUH4GMFV56` (the same certificate as 0.10.57), hardened runtime, secure timestamp, no debugger entitlement.
- Apple notarization accepted with zero issues. Submission `07f60b05-ebb6-4719-be2e-fc751e5e4016`. The ticket is stapled and Gatekeeper reports `Notarized Developer ID`.
- The exported app and the app extracted from the public ZIP both pass the distribution validation script.
- Sparkle signs with the existing `vamp-assistant` Keychain account; its public key matches the app's `SUPublicEDKey`. The feed and archive signatures verify. The feed lists 0.10.58 (137) above 0.10.57, 0.10.56, 0.10.54 and 0.10.53.
- Public archive: `Vamp-Assistant-0.10.58-build-137-public.zip`, 42,264,254 bytes.
- SHA-256: `734fd76bf7be1b281732bdc39480d83dc31589fc1ce0b693ec733f3fa2839462`.
- macOS unit checks: 1,145 tests, 51 existing skips, zero failures. The UI test runner could not enable automation mode on this machine, so UI tests did not run. The iOS companion suite was not run; no iOS files changed.
- Idle CPU measured on a local Release build of this source, with the window in front, a model loaded, and the deck open and hidden.

## Publication

[Release v0.10.58](https://github.com/Mesutcydev/vamp-assistant/releases/tag/v0.10.58) provides the ZIP and checksum. The signed feed is published at the existing GitHub Pages URL. Users of 0.10.53 through 0.10.57 receive it through Sparkle.
