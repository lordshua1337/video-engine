# Video Engine architecture

## Product

Video Engine is a clean-sheet production system operated by an agent under the user's direction. The local desktop and the agent operate the same editable revisions. A feature is available when a supported studio command or control can execute it and return a verified result. A one-off external edit does not establish engine capability.

## First implementation

- The Swift package provides `EngineCore`, `video-engine`, `VideoStudio`, and `video-engine-check`. The desktop workspace is SwiftUI and AppKit with AVFoundation pixel-buffer preview. The executable and desktop share the project, command, and render code.
- An SQLite WAL store holds immutable snapshots, an active revision pointer, and redo entries. The writer uses an immediate transaction, validates edit commands, rejects stale bases, and stores revised state atomically. Each project imports a verified content-addressed media copy. A portable package checkpoints the selected revision in a new database and copies its verified media; a package is a portable snapshot, not a live synchronized database.
- The current compositor compiles ordered track intervals to FFmpeg. Its implemented operators include source in-point, placement, crop, contain or cover, gain, constant retiming, simple grading, fades, captions, and layered composition. The app plays a rendered sequence preview. It does not yet have live Metal timeline playback or a managed HDR pipeline.
- The render cache uses the engine revision, FFmpeg version, input identities, clip controls, frame ranges, and profile. Intermediates contain independently encoded picture spans and uncompressed stereo audio. Final assembly encodes audio once and validates picture span, dimensions, frame count, and A/V duration. Output names are preserved and only a checked file is moved into place. This supersedes historical unreviewed approaches to fixed footage layouts.
- The authenticated worker is a loopback service with revision-pinned durable jobs, idempotent submissions, cancellation, and verified artifact retrieval. Supply a project scope before exposing it via a private Tailscale grant. The built-in client requires a private token file, rejects redirects, checks downloaded hashes, and uses HTTPS for nonlocal destinations. HTTPS termination and tailnet authorization belong to Tailscale.
- B-Roll Studio JSON is stored losslessly as a scene record. The separate pinned adapter compiles the supplied authoring source, serves it to a headless local Chromium instance, and renders frames at 25 fps. A ProRes plate is generated from the result. For referenced imported videos the adapter decodes indexed frames and renders those frames on seek. Re-editing, alpha, broader scene compatibility, and live timeline binding remain independently tracked.

The local speech adapter takes an explicit executable and model, decodes one source range to mono PCM, and stores the timecoded transcript with source, binary and model hashes. Search can cross segment boundaries. Creating caption edits validates the transcript's source, maps intervals through the chosen audio clip's source in-point, speed, and timeline position, and commits through the same revision-checked commands as manual captions.

The editorial handoff writes an OpenTimelineIO timeline with a selected revision, frame-rate and canvas metadata, audio lanes, and sequence markers. It stages relative media references, copies each source once, and verifies each copy against the project asset hash. The package is moved into place after assembly. The native project retains the authoritative visual and audio effects. The handoff stores their edit parameters as metadata and rejects unbaked retimes.

## Full architecture to build

Keep our own project graph and operator contract. Add shared real-time evaluation and matching proof renders with native Metal, qualified AVFoundation/VideoToolbox paths and explicit FFmpeg format adapters. Preserve rational frame and sample clocks. Add per-node dependency hashes, project format versioning, undoable graph editing, declared media and color boundaries, and sample-timed audio buses. Add OpenColorIO for color, OpenTimelineIO for editorial interchange, and qualified isolated external shot workers.

A first-class scene is editable data with an explicit coordinate space, timed states, source references, layers, animation curves, media, and shape/text/track/matte operators. Media workers expose declared outputs and provenance. A new effect should be possible as a composition of existing nodes. New operators enter through the versioned capability registry and test fixtures.

Plan stages are new engine and host qualification, first complete production, professional picture/audio/VFX, then library and feature-length qualification. The registry specifies 250 separately evaluated capabilities. It also tracks the two catalog counts, editable proof projects, final playback and long-form requirements when milestone evidence is available. See [qualification](qualification.md) for the evidence and acceptance boundaries.

## References

Use [Metal](https://developer.apple.com/documentation/metal), [VideoToolbox](https://developer.apple.com/documentation/videotoolbox), [FFmpeg filter documentation](https://ffmpeg.org/ffmpeg-filters.html), [OpenColorIO](https://opencolorio.readthedocs.io/en/latest/), [OpenTimelineIO](https://github.com/AcademySoftwareFoundation/OpenTimelineIO), [Blender headless rendering](https://docs.blender.org/manual/en/latest/advanced/command_line/render.html), and [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve) as primary upstream references.
