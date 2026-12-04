# Vamp Assistant 0.10.59 (138)

A comprehensive security, reliability, transport, and UI/UX release for Vamp Assistant on macOS and Vamp Companion on iOS.

## Highlights

- **QR-pinned TLS 1.3 transport & Bonjour discovery:** Remote Sessions now starts a native `Network.framework` TLS 1.3 listener (`LocalTLSServer`) with a per-Mac P-256 certificate (`RemoteTLSIdentity`) whose SHA-256 fingerprint is embedded in the pairing QR code (`fp=`). iOS verifies the pinned leaf certificate in constant time across all API, control, SSE, and H.264 streams. When Local Network access is enabled, the Mac advertises `_vamp._tcp` via Bonjour so Vamp Companion discovers nearby Macs automatically and follows DHCP IP changes.
- **Security hardening:** Hardened `CommandPolicy` shell checks, `WebFetchTool` private-host/redirect guards, `MCPOAuth` loopback/state handling, `LocalAPIServer` constant-time auth & Slowloris/header/peer limits, `RemoteMacTerminal` fork-safety & lock-screen auto-close, and strict Remote Unlock gating (allowed only over Tailscale or verified TLS 1.3; cleartext LAN HTTP remains blocked).
- **Concurrency & streaming reliability:** Fixed `MLXEngine` lock discipline, `ThermalMonitor` counters, `AgentSessionController` Codex thread/turn filtering and reasoning flushes, `MCPHTTPTransport` SSE buffering, `RemoteH264Encoder`/`Decoder` keyframe recovery, `RemoteAudioPlayer` interruption handling, `RemoteTerminalSession` PTY sizing/reconnect, and `RemoteDraftStore` persistence.
- **Design & motion polish:** Recalibrated `Hy.Motion` springs, added WCAG AA contrast fills (`Hy.badFill`, `Theme.dangerFill`) and Reduce Motion / Reduce Transparency guards, floating "Jump to latest / Follow live" pill, copyable language-tagged code cards, and cleaner iOS Remote Control HUD.

## Distribution verification

- arm64 Release archive with bundled runtimes, signed with Developer ID Application for team `PUH4GMFV56` (`60152611C263B0C491DAB4909058349B77E982A8`), hardened runtime, secure timestamp, no debugger entitlement.
- Apple notarization accepted with zero issues. Submission `6f773d39-b8a8-422b-8e1c-4a37a9cd7d0b`. Ticket stapled and Gatekeeper reports `Notarized Developer ID`.
- Both exported app and extracted public ZIP pass `scripts/validate-macos-distribution.sh`.
- Sparkle signed with `vamp-assistant` Keychain account matching `SUPublicEDKey`; both feed and archive EdDSA signatures verified.
- Public archive: `Vamp-Assistant-0.10.59-build-138-public.zip`, `42,326,723` bytes.
- SHA-256: `3b673267fde8428ddb2e557cb6ff0d302a59fc9276019f5a560743e805fe4855`.
- Verified suites: `BeetCodeTests` (37/37 passed) and `BeetCodeRemoteIOSTests` (54/54 passed).

## Publication

[Release v0.10.59](https://github.com/Mesutcydev/vamp-assistant/releases/tag/v0.10.59) provides the notarized ZIP and SHA-256 checksum. The signed Sparkle feed is published at `https://mesutcydev.github.io/vamp-assistant/appcast.xml`.
