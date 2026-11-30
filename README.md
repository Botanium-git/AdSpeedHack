# AdSpeedHack v1.14.0

## v1.14.0 changes

- Diagnostic: `native_view_snapshot` event (probe 3 s, 12 s, 25 s, then every 10 s of extended probes) with the native view tree of the ad window: class, frame in window coordinates, hidden/alpha, label/button text or accessibility label, tappable. The inside of WKWebViews is skipped. Purpose: find native UI that JavaScript cannot see (AppLovin's countdown).
- Session end: when a participating WebView is removed or detached and no remaining participant is visible, the session ends after the 6 s grace (`remaining_participants_hidden`). Before, a hidden Moloco WebView kept the session open across ads.
- Logs are written under `ver.1.14.0/`. Acceleration behavior is the same as v1.13.0.

## v1.13.0 changes

- AppLovin video pacing now also matches the AppLovin page path (`/tmp/al/<id>.html`), because AppLovin plays cached local video files (v1.12.0 only matched `applovin.com/` URLs and never triggered).
- Experiment: while a scaled playable iframe is shown and no top-document video is playing, the top document's `performance.now()` and rAF timestamps are scaled 4x as well (`Date.now()` in the top document is never scaled). Event: `top_time_scale`; probe field `top_timing.time_scale`.
- An ad session now ends when every participating WebView has been hidden or detached for two extended-probe checks (`participant_webviews_hidden`). Moloco hides its WebView instead of removing it, which kept sessions open and wrote the next ad into the same file.
- Logs are written under `ver.1.13.0/`.

## v1.12.0 changes

Experiments (based on v1.11.0 device logs; see NOTES.md):
- AppLovin video pacing: when a video from `applovin.com/` is present, the video is not seeked; its playbackRate is set so the remaining media finishes when 25 s of real time have passed since detection (1x–16x, rounded up to 0.25). Events: `paced_playback_started` / `paced_playback_released`.
- Playable game-time scaling: inside a same-origin iframe that has a canvas and no video, `Date.now()`, `performance.now()` and requestAnimationFrame timestamps run 4x (continuous, monotonic). Turns back to 1x if a video appears. `new Date()` is not scaled. Event: `playable_time_scale`; probe field `iframes[].timing.time_scale`.

Fixes:
- A video paused by the minimum-real-time hold is resumed when the hold ends (`held_video_resumed`).
- Probes are written only for the newest navigation session of a WebView, so each probe time appears once.
- AVPlayer acceleration is logged once per AVPlayerItem (was once per AVPlayer), with `item_url`, `item_duration_seconds`, `avplayer_reused`.

Logs are written under `ver.1.12.0/`.

## v1.11.0

v1.11.0 is a diagnostic-only release. Acceleration behavior is the same as v1.10.0.

## v1.11.0 diagnostics

- Extended probes: after the initial probes (0–25 s), the diagnostic script keeps running every 5 s up to 180 s while the WebView is visible. Extended probes do not inject or re-run the acceleration script. They stop when the WebView is hidden/detached for two checks in a row (`wk_extended_probe_stopped`).
- Each probe records `probe_phase`, `native_window_attached`, `native_effectively_visible`, `document_visibility`.
- Timing counters (pass-through, no change to delays or return values) in the top document (`top_timing`) and in each same-origin iframe (`iframes[].timing`): calls to `requestAnimationFrame`, `performance.now`, `Date.now` (iframes only), `setTimeout` / `setInterval` with original delay buckets and the last 40 delays over 1 s, plus whether each wrapper is still installed.
- `iframe_accel_installed` async event records when the iframe acceleration was installed, including the iframe's own `performance.now()` at that moment.

## v1.10.0

## Runtime behavior

- Normal ads keep the existing full-speed behavior.
- Known problem families currently recognized:
  - Gossip Harbor (`oe8f937c_`)
  - VoidPet (`o9147b6a_`)
  - Meje Kyodan (`o6b5ee74_`)
- These families are accelerated immediately.
- Their HTML5 video is prevented from reaching the terminal end while the first 25 seconds of real wall-clock time have not elapsed.
- Once 25 seconds have elapsed, playback is released and may finish normally.
- This does not spoof reward callbacks, SDK completion events, network responses, or reward state.
- Diagnostic fields report the family, elapsed real time, and whether the 25-second minimum has elapsed.

The 25-second value is intentionally conservative and remains a test value; the actual lower boundary has not yet been established.

## Log continuity

Before a new JSONL is committed, ASH checks the immediately preceding session.

A previous log is reused only when:
- the gap is at most 6 seconds,
- the new fingerprint was already observed in that session, and
- creative IDs do not conflict when both sides provide them.

Each active session keeps the set of every fingerprint observed because a fingerprint can evolve while one ad is loading.

A successful merge writes `ad_session_reconnected_by_fingerprint` to the existing JSONL and keeps the existing `ad_session_id`.

This is deliberately narrower than merging every matching fingerprint: the same creative shown again later must remain a separate ad/log.

## Unchanged

- HTML5 playback rate / seek boost
- playable timer acceleration
- same-origin iframe acceleration
- AVPlayer acceleration
- weak iframe candidate policy
- reward success is never inferred from SDK/network/video events
