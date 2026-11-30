# AdSpeedHack v1.11.0

v1.11.0 is a diagnostic-only release. Acceleration behavior is the same as v1.10.0.

## v1.11.0 diagnostics

- Extended probes: after the initial probes (0–25 s), the diagnostic script keeps running every 5 s up to 180 s while the WebView is visible. Extended probes do not inject or re-run the acceleration script. They stop when the WebView is hidden/detached for two checks in a row (`wk_extended_probe_stopped`).
- Each probe records `probe_phase`, `native_window_attached`, `native_effectively_visible`, `document_visibility`.
- Timing counters (pass-through, no change to delays or return values) in the top document (`top_timing`) and in each same-origin iframe (`iframes[].timing`): calls to `requestAnimationFrame`, `performance.now`, `Date.now` (iframes only), `setTimeout` / `setInterval` with original delay buckets and the last 40 delays over 1 s, plus whether each wrapper is still installed.
- `iframe_accel_installed` async event records when the iframe acceleration was installed, including the iframe's own `performance.now()` at that moment.
- Logs are written under `ver.1.11.0/`.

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
