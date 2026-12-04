Run the behavioral checks on a machine with Swift:

```sh
swiftc -package-name modules Metal/Modules/Audio/Features.swift Metal/Modules/Match/Candidate.swift Tests/LegacyDailyMixRanking.swift Tests/DailyMixEngineChecks.swift -o /tmp/daily-mix-checks
/tmp/daily-mix-checks
swiftc -package-name modules Metal/Modules/Core/Files.swift Metal/Modules/Core/ListeningEvent.swift Tests/ListeningHistoryChecks.swift -o /tmp/listening-history-checks
/tmp/listening-history-checks
```

GitHub Actions runs both programs before the unsigned iOS build. It also compiles
the embedded wave and remix shader pipelines on runners with a Metal device.
Runners without a GPU explicitly report that shader runtime validation is unavailable.

Listening history is stored locally in `Documents/telemetry.json`. Version 1 data
remains readable. New session records include source, end reason, actual listening
time, media progress, start time, manual intent, mix ID, and new favorites.
`dailyMixQuality` summarizes up to the most recent 1,000 retained session records
(with a 90-day maximum age): mix impressions, early rejection rate, fraction heard
at least 85%, and fraction newly favorited. Timer stops and failures are excluded
from the quality denominator. This is an observational baseline, not an A/B test.
No analytics service or upload is used.

Device checks for the interaction changes:

- Play each Your Vibe mode, use fast skips, and let several songs finish with
  DJ Transitions enabled. Verify that appending recommendations preserves the
  current track and already upcoming queue. With a tiny library, confirm that
  fallback playback remains usable.
- Upgrade a build with Daily Mix persisted as the playback source. Check the
  same order, track, playback position, history, Favorites and playlists.
- Import at least 20 new files. Confirm that Indexing Library starts automatically.
  Background the app, lock the device, and reopen it after an OS-granted run.
  Check the current stage, saved checkpoints and last interruption in Diagnostics.
- Cancel an import activity through iOS, then verify that deferred indexing can
  resume. Test cooling from Serious or Critical without restarting Metal.
- On a SideStore installation, check that tapping a delivered notification starts
  its displayed Your Vibe mode. Tap a suggested widget track while Metal is closed
  and while another track is playing. Confirm that the card's track plays first
  and that subsequent picks belong to Your Vibe.
- Manually switch songs, go back, seek to the end, and pause/resume. These actions
  should not create early rejection events. A seek should not inflate listening.
- Shake while playing Your Vibe or a track-based vibe. Check that the selected
  station retains its existing interaction and that Reduce Motion is respected.
- Open Sleep Timer from the player menu. Drag the dial across both ends, select
  presets, use VoiceOver adjustments, and check light/dark appearance and large
  text. Drag the ring vertically and diagonally: the sheet and its scroll view
  must stay still. Drag outside the dial to verify normal sheet gestures. Check
  that the orange Set timer button has readable text in both themes.
  Set, update, cancel, and reopen an active timer. A deadline fades playback
  over five seconds; changing songs during the fade must restore normal volume.
  With AI DJ and repeat enabled separately, let a song end during the fade: the
  player must stop without a crossfade or automatic next/repeat.
- Verify the timer while background audio is playing, and return after its
  deadline. Its stop must be tagged `sleepTimer`, without a negative taste signal.
