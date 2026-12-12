# Qualification

## Reproduce the current checks

A tested Mac with Swift 5.10 or later and FFmpeg on PATH can build the app and run the checks. Use `scripts/build-app.sh` for the application bundle and the CLI. Build `video-engine-check` from the Swift package and run it directly. This executable avoids reliance on XCTest on machines with standalone Apple developer tools.

- Run `video-engine-check` for revision round-trip, undo and redo, same-project concurrent writers, atomic edit rejection, track locks, variant independence, split and ripple, audio sample arithmetic, caption text, B-roll JSON round-trip, cancellation, and end-to-end software export and cache checks.
- Run `python3 scripts/worker-smoke.py /path/to/video-engine` for the live authenticated loopback worker. It uses a disposable project, local random credential, replay, stale-base rejection, cancel, restart, scope, and downloaded hash checks.
- Use the supplied B-Roll Studio archive as an explicit local dependency. Install the pinned adapter with `npm ci --prefix Adapters/Broll`. Store the actual supplied archive in private project storage. Set `VIDEO_ENGINE_BROLL_RUNNER` to the absolute adapter entry and `VIDEO_ENGINE_BROLL_ARCHIVE` to the approved ZIP path. Render a JSON scene from the archive and verify decoded frame count and visible state changes.
- Use the exact binary and actual runtime surface when testing ownership, concurrency, rendering, playback, and cancellation. Current checks use purpose-built synthetic assets and the supplied labeled screen simulation. They use zero HeyGen credits.

- Run `scripts/qualify-speech.py ENGINE WHISPER_CLI MODEL` to process a synthetic local read from audio through transcription, phrase search, editable caption creation, and video output. The current qualification uses whisper.cpp v1.7.6 CPU mode and tiny.en. The recorded model SHA-256 is `921e4cf8686fdd993dcd081a5da5b6c365bfde1162e72b08d75ac75289920b1f`.
- Run `scripts/stress-fixture.py ENGINE DESTINATION --seconds 90` for a multitrack endurance run. The script supports `--seconds 5400 --full` for target-machine exercises. A repeated technical fixture alone is insufficient for the full production gate.
- Run `python3 scripts/qualify-resume.py ENGINE DESTINATION/fixture.videoengine 'Multitrack stress'` on the stress fixture. It interrupts the render process group after the first segment receipt, checks for absence of partial delivery, retries on the same cache, and compares to a cold render.
- Run `python scripts/qualify-handoff.py ENGINE` in an environment with OpenTimelineIO 0.18.1 installed. It moves the output package and independently reads its editorial timing and relative media links. The official Apple Silicon CPython 3.11 wheel passed. The locally compiled CPython 3.14 extension failed on its own empty-timeline control.

- The Reel qualification checks a valid full-resolution render and deliberate failures for presenter area over half, too much time uncovered, foreground that misses the face, a short crossing, an opacity-only reveal, and duplicate presenter layers. Invalid full exports leave no output. For a configured portrait sequence, run `reel-check` against the same revision chosen for export and inspect the actual frames separately.

## Observed milestone proof

- The first native preview exposed a crash after the export had already succeeded. The revised AVFoundation frame view was exercised in the ad-hoc signed QA build. Open Test Project rendered 350 frames, the native playhead advanced, Add Marker committed a new revision, and Undo restored the reviewed preview revision.
- The revised supplied refund scene rendered a nine-second 1080×1080 ProRes plate that decoded to 225 frames. The late frame showed the request blocked, routed to Ops, and zero paid while awaiting review.
- A separate end-to-end synthetic narration fixture produced editable landscape and portrait sequences using the actual B-roll plate. Each 54.96-second preview decoded to 1,374 frames. It used local scratch narration. This establishes the tested assembly path and is not the planned 60–90-second creative acceptance piece.
- A motion fixture passed at a selected subrange. Decoded pixels demonstrated translation and fade at the intended clip-relative frames. The curve evaluator and project validator also passed sampled points and an illegal-opacity case.
- Local whisper.cpp v1.7.6 inferred a timed transcript for scratch speech. The checked spoken phrase resolved to the right segment, linked caption clips started at the selected audio position, and the fixture with captions rendered and decoded.
- A distinct 90-second software proxy stress fixture exercised eight video and eight audio tracks across nine chapters. It decoded 2,250 frames, accounted for 4,320,000 audio samples, and rendered in 38.3 seconds on the development Mac. This is separate from feature-length and live Studio qualification.
- In a hard-interruption test using that same fixture, the retry reused one completed segment. The resumed and cold exports decoded to 2,250 frames, accounted for 4,320,000 audio samples, and matched SHA-256 `e751c7c3210aa532592242bf97cb2545094d31a8a2de62951bfec94cae0a34dd`. This tests the CLI renderer and local cache. It does not establish mid-job recovery of the remote worker.
- The authenticated loopback run verified project scope, replay, queued cancellation, conflict, restart, artifact hashes, and token rotation. The Mac Studio's SSH port responded over Tailscale, but the available login was denied. The live target worker is pending.
- The official OpenTimelineIO library read a relocated handoff at 30000/1001, including source trims, two audio lanes for overlapping clips, gaps, markers, captions, and three hashed media copies. An existing destination was preserved and an unbaked retime produced a clear rejection with no partial output. Import into a third-party editor remains open.

- An approved existing 31.48-second presenter and interface test was assembled from original footage in a private project. The portrait check measured 35.94% maximum presenter placement, seven 1.40-second crossings and 4.72 seconds maximum uncovered. The rendered file decoded all 787 frames at 1080 × 1920 and 25 fps. The reopened package returned the same Reel report. Eight distributed samples had zero measured dialogue offset at 8 kHz. Phone-size decoded frames and transition sequences were inspected. Sound-on listening and a fresh provider export were outside this proof.

## Evidence levels

| State | Required evidence |
| --- | --- |
| Planned | Defined capability and acceptance checkpoint. |
| Partial | A working subset or implementation with required coverage still open. |
| Verified local | The stated feature passed its complete intended local acceptance without representing remote deployment. |
| Verified Studio | Proven with the released worker, from the chat-side client, on the enrolled Mac Studio. |

Keep a test corpus for frame timing, color and audio, capture, editorial speech, compositing, project failures, and full productions. Include deliberately wrong results to prove the tests detect real defects. Binary integrity, visual judgment, and remote host proof are independent.

## Release gates

1. Pin a release candidate. Check that the native app, CLI, and worker use the same project and command contracts.
2. Run the focused tests for every capability ID. Require separate evidence for effect quality, editorial judgment, authoring usability, and faithful output interchange. Measure known position and timing with fixtures and inspect actual renders in motion.
3. Run feature combinations on different full productions, including a short with evidence-driven motion, a two-person cut, a lesson, a chaptered presentation, and a connected clip set. Watch both delivered formats where relevant. Test unfamiliar creative directions, with revisions through the installed engine.
4. Prove remote scope, access, replay, cancellation, transport, and restart from the actual operator host. Verify remote artifacts independently. Keep the real Studio enrollment separate from a loopback fixture.
5. Run a 90-minute 1080p25 project with eight picture and eight sound tracks, transitions, edits, graphics, captions, and VFX. Decode all 135,000 frames, check A/V synchronization across chapters, and interrupt and resume. Use a separate 4K and 10-bit finishing exercise.
6. Qualify 2,000 distinct editable layouts and 2,000 distinct editable animations by structural differences, semantic use, source and license records, editable controls, renders, and family motion review. Color, text, and aspect changes do not increase those counts.
7. Verify an installable build on the target Mac with the UI and worker. Report exact coverage and failed checks before calling a capability complete.
