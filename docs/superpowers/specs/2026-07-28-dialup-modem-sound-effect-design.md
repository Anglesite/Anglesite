# Optional dial-up modem sound effect — design

**Issue:** none tracked yet — small, additive settings feature.
**Date:** 2026-07-28; audio synthesis and playback redone 2026-12-24
**Status:** current

## Goal

Add an optional, off-by-default sound effect that plays a nostalgic dial-up
modem handshake sound while the user is waiting on a long-running "loading"
operation: the dev server starting up, and a deploy running. Purely decorative
— no effect on functionality, timing, or state.

## Decisions (locked in brainstorming)

| Decision | Choice |
|---|---|
| Audio source | Synthesized procedurally in Swift (no bundled recording, no licensing question), from the signals that the standards define (2026-12-24) |
| Length | One call of about 19 seconds, played one time; then silence, as with a real modem (2026-12-24, was a loop of 5 seconds) |
| Handshake flavor | K56flex — the standard Hayes' 56K modems actually spoke (Hayes/Rockwell/Lucent alliance), not the competing USR-backed x2 standard |
| Triggers | Dev-server startup (`StartupProgressModel`) **and** a publish that the owner asks for (`DeployModel.onPhaseTransition`); an automatic publish after an edit is silent (2026-12-27) |
| Overlap across windows | Per-window; two windows loading at once can play independently (no app-wide coordination) |
| Overlap within one window | Not coordinated either — two independent `DialupSoundEffectPlayer` instances (one for startup, one for deploy); a rare simultaneous case would layer, not break |
| Default | Off |
| Scope boundary | Backup and Audit share the same `Phase`/`onPhaseTransition` shape and could get this later, but are explicitly out of scope for this change |

## 1. Audio synthesis (`AnglesiteCore`)

`DialupModemSoundEffect` computes a whole call as `[Float]` PCM samples. `DialupModemSignals`
holds the signal generators, the line and the speaker. Both use only `Foundation` math (no
`AVFoundation` import), so they compile and unit-test on the Linux CI lane like the rest of
`AnglesiteCore`. The output is deterministic: noise comes from the V.34 scrambler and a fixed seed.

The first version was a sketch: two chirps for line probing, eight steady tones for the training
hiss, and one modem at a time. The hiss was therefore a chord, and nothing overlapped. Now each
part is the real signal.

### Principles

- **One sample rate, 8000 Hz.** This is the rate of the telephone network
  ([G.711](https://www.itu.int/rec/T-REC-G.711/en)) and the symbol rate of a 56K server, so a server
  symbol is one sample. The audio engine converts it for the output device.
- **Two tracks.** Each modem sends on its own track. The answerer is heard after a line delay of
  10 ms, and each modem reacts to what it hears, so the two overlap where they do in a real call.
- **Real levels.** Levels are in dBm0. What comes from the network goes through G.711 µ-law, the
  3.4 kHz limit of the telephone exchange and 4 dB of line loss. The calling modem is louder,
  because its speaker is at its end of the line.

### The call

| Start (s) | Part | Signal | Source |
|---|---|---|---|
| 0.3 | Dial tone | 350 + 440 Hz, -13 dBm | [Precise tone plan](https://en.wikipedia.org/wiki/Precise_tone_plan) |
| 1.2 | Dialing | DTMF for **802-748-1210**, 95 ms on and 95 ms off | [Q.23](https://www.itu.int/rec/T-REC-Q.23/en); [register S11](https://support.usr.com/support/5670/5670-ug/technical.html) |
| 3.8 | Ringing | 440 + 480 Hz, -19 dBm, answered in the first ring | Precise tone plan |
| 5.4 | V.8 bis | CRe (1375 + 2002 Hz, then 400 Hz), CRd (1529 + 2225 Hz, then 1900 Hz), then CL, MS and ACK(1) in 300 bit/s V.21 | [V.8 bis](https://www.itu.int/rec/T-REC-V.8bis/en), transaction 12; [RFC 4734](https://datatracker.ietf.org/doc/html/rfc4734) |
| 8.2 | Answer tone | ANSam: 2100 Hz, 15 Hz amplitude modulation, a phase reversal every 450 ms with no gap | [V.8](https://www.itu.int/rec/T-REC-V.8/en), [V.25](https://www.itu.int/rec/T-REC-V.25/en) |
| 9.3 | V.8 menus | CM from the caller and JM from the answerer, at the same time, then CJ | V.8, [V.21](https://www.itu.int/rec/T-REC-V.21/en) |
| 10.5 | Probing and ranging | INFO0 at 600 bit/s; Tone A (2400 Hz) and Tone B (1200 Hz) with phase reversals 40 ms apart; L1 and L2 (21 cosines from 150 to 3750 Hz, without 900, 1200, 1800 and 2400 Hz) in each direction; INFO1 | [V.34](https://www.itu.int/rec/T-REC-V.34/en), phase 2 |
| 12.4 | Server training | Scrambled µ-law symbols, 8000 per second | K56flex, see below |
| 15.0 | Js, then the caller's training | A pattern of 32 symbols that repeats; the caller answers with S, PP and TRN at 3200 symbols per second | K56flex; V.34, phase 3 |
| 17.0 | Second server training | Both modems send at the same time | K56flex |
| 18.9 | Data | Both modems at many levels; then the speaker goes off | V.34 |

802-748-1210 is the number for
[The Kingdom Connection](https://web.archive.org/web/19971021061542/http://www.kingcon.com/), a BBS
the user was once sysop of.

The durations that the standards leave open are at the fast end of a real call. A
[patent on faster 56K start-up](https://patents.google.com/patent/US7277531) gives 22.5 to 27
seconds for a usual V.90 call, with the log-in.

### What is not documented

K56flex was never published. Its call setup is V.8 bis, V.8 and V.34, which are public. For its
training, the order and the lengths of the long parts (TRN1C, Js, the silence, TRN2A, TRN2B) come
from [libv90modem](https://github.com/v9x-labs/libv90modem/pull/18), an open-source modem that
rebuilt K56flex and compared it with real servers. A [recording of a real call](https://goughlui.com/2018/06/10/project-record-a-k56flex-dial-up-modem-connection/)
shows that K56flex has no digital impairment learning, so the two "bongs" that people know from
V.90 are correctly absent. These parts are stand-ins, and the code marks each one:

- the bytes of the K56flex field in the V.8 bis messages (zeros after the country code);
- the short tone before each server training, which is the R signal of V.90;
- the lengths of TRN1A and TRN1B (2040 symbols, the minimum in V.90);
- which parts of the training have a filtered sound. The author of the recording hears "a few
  different high-pass filters" that cut in and out;
- the 32 symbols of Js;
- the speaker: a small one, with little below 400 Hz and a resonance near 1.6 kHz.

## 2. Playback (`AnglesiteApp` / `AnglesiteAppCore`)

`DialupSoundEffectPlayer` (behind a small `DialupSoundEffectPlaying` protocol
for injection) wraps `AVAudioEngine` + `AVAudioPlayerNode`:

- Computes the samples one time for all players, in a detached task, so that the
  main actor is free while a site opens. The buffer is built when they arrive.
  A `stop()` that comes first cancels the call.
- `play()` schedules the buffer one time, and checks
  `AppSettings.shared.playsDialupSoundEffect` first — a no-op (the audio engine
  is never touched) when the setting is off.
- The call does not repeat. After about 19 seconds the modems are connected and
  the sound ends, also when the operation goes on. This is what a modem does at
  its usual setting (`ATM1`,
  [speaker on until CONNECT](https://support.usr.com/support/5670/5670-ug/technical.html)).
  A short operation ends in the middle of the call.
- `stop()` halts the engine, and so does the end of the call, to release the
  output device. No fade-out for v1 — an abrupt cutoff is
  acceptable for this effect.
- Both methods are idempotent (calling `play()` again before `stop()`, or
  `stop()` while already stopped, is a harmless no-op). So a call that ended
  does not dial again during the same operation.

This mirrors `CompletionNotifier`'s existing shape: the parts that are pure
logic are unit-tested elsewhere, and this AppKit/AVFoundation-touching glue
stays thin and untested directly, consistent with how `CompletionNotifier`
itself (and `SiteWindowModel`'s existing hook-composition closures) are
already handled in this codebase.

## 3. Trigger wiring

### Dev-server startup

`StartupProgressModel` owns its own `DialupSoundEffectPlayer` instance
internally (constructed the same way it already constructs its default
`StartupTimingStore`/`LogCenter` dependencies). `begin(siteID:)` calls
`play()`; `stop()` (already called from the `.ready`/`.failed`/`.idle`
branches of `ingest(state:)`) calls the player's `stop()` too.

### Deploy

`SiteWindowModel.init` already layers extra per-window behavior onto
`DeployModel.onPhaseTransition`, on top of `CompletionNotificationHub.wire(...)`
(see the existing `sync.deployCompleted()` wrapping at
`SiteWindowModel.swift:256-260`). Add a third layer there:

```swift
let deploySound = DialupSoundEffectPlayer()
let deployHook = deploy.onPhaseTransition
deploy.onPhaseTransition = { [weak self] siteID, phase in
    deployHook?(siteID, phase)
    if case .succeeded = phase { self?.sync.deployCompleted() }
    if case .running = phase { deploySound.play(forPublishOf: deploy) } else { deploySound.stop() }
}
```

`play(forPublishOf:)` does nothing for an automatic publish. That one follows every saved edit, so
the modem dialed while the owner wrote (2026-12-27). Publish Site, Siri, Shortcuts and AppleScript
still play the call. Resume Publishing hands its changes to the automatic queue, so it is silent too.

Sound plays only during `.running`; every other phase (`.idle`, `.succeeded`,
`.failed`, `.blocked`, `.workerNameConflict`,
`.webmentionPaidPlanConfirmationNeeded`) stops it — including the two "parked
on a sheet, waiting for user input" phases, which is correct: nothing is
actively loading while the user is looking at a token/conflict/confirmation
sheet.

## 4. Settings

New `AppSettings.Key.playsDialupSoundEffect`
(`"anglesite.playsDialupSoundEffect"`), plain `Bool`. Absent defaults to
`false` via `defaults.bool(forKey:)`'s normal behavior — no
inverted-from-absent trick needed since the default is off.

Surfaced in `GeneralSettingsView` (`SettingsView.swift`) as a new "Sound"
section:

- Toggle: **"Play dial-up sound while loading"**
- Caption: **"Plays one nostalgic dial-up modem call while the preview starts
  up or while you publish, then goes quiet. Purely decorative — off by
  default."**

One toggle covers both triggers; no per-trigger settings.

## 5. Testing

- `AnglesiteCoreTests`: the tests measure the finished sound, not the code that
  made it. They decode the DTMF digits and the V.8 menu, find the phase
  reversals of the answer tone, check the line-probing tones and their gaps, and
  check that the training is a hiss with power in every band. They also check
  the order, the length, the peak level and that the output is deterministic.
- No test can say that it sounds right. A person must listen to it.
- `DialupSoundEffectPlayer` and the `SiteWindowModel`/`StartupProgressModel`
  wiring stay untested directly, matching the existing convention in this
  codebase — neither `StartupProgressModel` nor `SiteWindowModel`'s hook
  composition closures (e.g. the existing `backupHook`/`deployHook` layering)
  have dedicated unit tests today; only the pure `StartupProgressEstimator`
  does (`StartupProgressEstimatorTests`).

## Out of scope

- Backup and Audit (`BackupModel`/`AuditModel`) share the same
  `Phase`/`onPhaseTransition` shape and could get this sound later as an
  obvious, small follow-up — not included here.
- No volume control, no alternate sounds, no fade-out on `stop()`.
- No bundled audio asset — everything is synthesized at runtime.
