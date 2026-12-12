# Video Engine

Native Mac editing workspace, revisioned project engine, and operator-controlled render worker. The first milestone includes media import, timeline edits, independent sequence variants, captions, preview and MP4 export, portable selected-revision packages, an authenticated worker, and a local adapter for supplied B-Roll Studio scenes.

Check the [capability registry](engineering/capabilities.json) for the scope and status of the full studio. [Engineering architecture](engineering/architecture.md), [qualification and release gates](engineering/qualification.md), and [the correction log](engineering/corrections.md) govern continuing development.

Use the [video editing guide](engineering/video-editing-guide.md) for dialogue pacing, pronunciation review, picture coverage, captions, and export checks. The [research notes](engineering/video-editing-research.md) link to the sources and summarize their application.

## Get a local build

Requires macOS 14 or later, Apple developer tools, and a current FFmpeg build with `ffprobe`, `libx264` and AAC. From this checkout:

```sh
scripts/build-app.sh /absolute/path/to/a/new/build-directory
```

Use the included `Video Engine.app` and `video-engine` executable. In the app, open the test project to exercise the studio without importing production footage. The fixture contains generated calibration signals. Use the preview button to render the current revision. Preview shows its actual revision after another edit. The app exposes notes, media, a track timeline, sequence selection, a clip inspector, history, and caption and video exports.

## Operate through the CLI

```sh
video-engine doctor
video-engine fixture /private/tmp/example.videoengine
video-engine inspect /private/tmp/example.videoengine
video-engine render /private/tmp/example.videoengine 'Main sequence' /private/tmp/example-mp4.mp4 --proxy
video-engine render /private/tmp/example.videoengine 'Portrait sequence' /private/tmp/example-reel.mp4
video-engine captions /private/tmp/example.videoengine 'Main sequence' /private/tmp/example.srt
video-engine analyze /private/tmp/example-mp4.mp4
video-engine package /private/tmp/example.videoengine /private/tmp/example-portable.videoengine
video-engine editorial-handoff /private/tmp/example.videoengine 'Main sequence' /private/tmp/example-handoff
```

Use a fresh path for each output. `edit` accepts a JSON array of revision-checked commands. This example sets production notes without modifying picture or sound:

```json
[
  {"setEditorial":{"_0":{"brief":"Explain the result.","research":"","script":"","notes":""}}}
]
```

Run it with `video-engine edit PROJECT BASE edit.json --label "Set production notes"`. Use `setMotion` with editable, clip-relative X, Y, and opacity points to create a reveal or move. Point curves are hold, linear, or smooth. The Swift types in `EngineCore` define the other command bodies and validate references, edits, and timing. Assets are hashed on import and checked on render. Current output is H.264/AAC with the selected canvas, frame rate, and a decoded-frame and sync receipt. The signal analysis command reports black and silent intervals. The separate local speech adapter can find spoken phrases and turn selected dialogue into editable caption clips. It works with an explicitly configured, trusted Whisper CLI and model. Segment timings come from the model; line breaks within each segment use proportional timing and remain editable.

The editorial handoff contains an OpenTimelineIO file, a relative media folder with checked copies, and an SRT when the sequence has enabled captions. It transfers picture and audio cuts, gaps, source in-points, and markers. Overlapping audio gets separate lanes. Bake retimed sources before exporting. Placement, grade, opacity, motion, and gain remain in Video Engine metadata. Export an MP4 reference if the receiver needs to match the rendered composition. Check the receiving editor's behavior before relying on it for delivery.

```sh
video-engine transcribe INPUT.wav /path/to/whisper-cli /path/to/model.bin /private/tmp/transcript.json
video-engine find-phrase /private/tmp/transcript.json "the evidence"
video-engine captions-from PROJECT SEQUENCE AUDIO_CLIP_ID /private/tmp/transcript.json CAPTION_TRACK_ID
```

## Worker and remote operation

Run the worker under the dedicated Studio service account, with a project workspace containing `projects/PROJECT_UUID`, a private 64-hex-character credential file, and local scratch. The loopback worker never binds directly to the LAN.

```sh
video-engine worker WORKSPACE 8765 TOKEN_FILE --project PROJECT_UUID --scratch SCRATCH
video-engine remote http://127.0.0.1:8765 TOKEN_FILE get /v1/health
```

Use local unscoped mode only when creating test projects. When installing on the actual Studio, use project scope and a private approved tailnet endpoint. The TLS client accepts the paired server URL, rejects redirects, and verifies downloaded artifacts. Keep tokens outside the repository. See [the Studio runbook](engineering/studio-runbook.md) for provisioning and acceptance.

## B-Roll Studio

The adapter accepts the supplied authoring archive from private project storage. Install its pinned dependencies and set the adapter and archive paths per [qualification](engineering/qualification.md). Use `broll-import` to retain an editable JSON source in the project and `broll-render` to generate a ProRes layer. Reference imported media with `asset:<SHA256>`. The authoring archive and project media are separate dependencies.

Use Apple Silicon for the current verified environment. Worker pairing on the Mac Studio, signed distribution beyond local ad hoc packaging, live Metal evaluation, and the remaining planned studio capabilities require their own acceptance evidence.
