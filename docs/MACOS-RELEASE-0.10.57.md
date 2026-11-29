# Vamp Assistant 0.10.57 (136)

The Spotlight × Theater redesign of the Mac app. Native macOS chrome and glass, one accent, every size on a 4 pt grid, type on a 1.2 ratio from 13 pt, motion on ×1.618 durations from 100 ms. The inference runtimes and the iOS companion are unchanged from 0.10.56.

## Design

- **Window.** The chat deck, the conversation and the agent lane sit 8 pt apart and 8 pt from the window edge. Their corners are concentric with the window's own corner, so the curves run parallel. The deck holds the traffic lights. The lane starts below the toolbar band, so the toolbar buttons never sit on its corner. The toolbar holds the stacked-cards chat control and New chat beside the traffic lights, a centred 36 pt title pill (the height of the native toolbar glass) that opens the chat and command switcher (⌘K), and Browser, Simulator and Agent lane on the right.
- **Every window size.** The breakpoints come from the parts. The lane docks at 1168 pt (8 + 256 deck + 8 + 608 chat + 8 + 272 lane + 8) and floats over the chat below that. The deck docks at 888 pt and floats below that. Under 640 pt wide the gutters drop to 16 and turn headings step down from 19 to 16. Under 600 pt high the start screen drops its subtitle. The minimum window is now 600 × 480.
- **Deck.** Chats are cards: title, age, and a line of the latest message. A live dot marks a working chat, and the chosen chat gets an accent wash. Every row shares one 12 pt text edge. Search, the project switcher and imported chats stay at the top. The foot shows the model's full name with its state on the line below, plus Settings.
- **Start screen.** One question, with the composer resting 96 pt below the middle. On the first message it glides to the bottom.
- **Composer.** Auto, Plan and Goal mode tabs sit on top of a single raised card. Under the draft is one row of quiet 32 pt controls: attach, context, the model (named in full when there is room), project, options, the context ring and Send. Send turns into Stop while the agent runs, and a 2 pt progress line runs across the top, amber while it waits for you. Follow-ups queue from the same row.
- **Transcript.** It reads like a document in a 640 pt column. Your turns are 19/28 semibold headings and Vamp's replies are 16/24 prose. Tool work is a quiet list of step nodes: done, running, waiting, skipped, to do. Code sits on a raised block with Copy. Approvals dock above the composer with Deny, Always here and Allow once. A run that changed files ends in a card with Revert and Review. Older turns step back to 60 % and then 40 % opacity.
- **Agent lane.** It shows the run's steps live, a context gauge, and Undo checkpoint and Review.
- **Appearances.** Dark (#1C1C1E), light and OLED (true black, hairlines instead of fills, no blur, nothing bright that stays still). The accent defaults to the macOS accent colour.
- **Motion.** A slow sheen crosses the glass panels every 13 s. Live dots breathe, running steps shimmer, and new messages rise into place. Switching chats arrives from depth. Reduce Motion turns all of it off.

## Fixes

- Accent, typeface and text size in Settings now take effect. The modifier that copied them into the theme returned its content unchanged, so SwiftUI never ran it and every install stayed on the built-in Beet accent.
- Earlier builds stored Beet or Graphite as an implicit default. Those move to System once. Any other accent you picked is kept.
- Switching between dark and OLED now redraws every surface immediately.
- The ⌘K switcher lists recent chats from the deck's own copy instead of decrypting the history again.
- The deck highlights a chat opened from ⌘K or another window.
- The dimmed layer under a floating panel is a real button, so VoiceOver and Full Keyboard Access can close the panel.

## Distribution verification

- arm64 Release archive with bundled runtimes, signed with Developer ID Application for team `PUH4GMFV56`, hardened runtime, secure timestamp, no debugger entitlement.
- Apple notarization accepted with zero issues. Submission `c82eb0b9-395a-4473-a198-e8fec2269813`. The ticket is stapled.
- The exported app and the app extracted from the public ZIP both pass deep strict signature checks, stapled-ticket validation and Gatekeeper (`Notarized Developer ID`).
- Sparkle 2.10.0 signs with the existing `vamp-assistant` Keychain account; its public key matches the app's `SUPublicEDKey`. The new feed and archive signatures verify. The feed lists 0.10.57 (136) above 0.10.56, 0.10.54 and 0.10.53.
- Public archive: `Vamp-Assistant-0.10.57-build-136-public.zip`, 42,263,747 bytes.
- SHA-256: `1c249d42affdcd35e304ec22105c7a0d97a056e0365024d817db8be0cdf14bcc`.
- macOS unit checks: 1,145 tests, 51 existing skips, zero failures. The iOS companion suite was not run; no iOS files changed.
- Checked in the running app at full screen 1512 × 982, regular 1280 × 800, compact 1024 × 700, narrow 800 × 640 and the 600 × 480 minimum; in dark, light and OLED, including a live switch between dark and OLED; with the window active and inactive; and with the deck and lane docked and floating.

## Publication

[Release v0.10.57](https://github.com/Mesutcydev/vamp-assistant/releases/tag/v0.10.57) provides the ZIP and checksum. The signed feed is published at the existing GitHub Pages URL. Users of 0.10.53, 0.10.54 and 0.10.56 receive it through Sparkle.
