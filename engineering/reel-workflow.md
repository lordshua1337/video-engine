# HeyGen master, LinkedIn edit, and Instagram Reel

## Production order

1. **Verify the workflow.** Read the current owner instructions and approved references. Use an independent editable composition for each format. Keep rejected treatments in the source archive with their decision recorded.
2. **Save the plain master.** Review the quote, balance, and job authorization before opening a render. Save the completed, unstyled presenter download and verify its picture, voice, runtime, and identity. Retain the original recording and provider receipt.
3. **Save the LinkedIn edit in HeyGen.** Open the eligible native avatar video in Magic Edit. The approved starting treatment is Say it, show it with Indent Wheel. Anchor the phrase just below the speaker’s mouth, keep lips and eyes clear, and place the words so they appear to come out as the speaker talks. Follow shot position and time meaningful word emphasis against the line. Add or replace media on the spoken cue and verify the preview before saving the separate 1920 × 1080 cut. Check any export quote first. AI Studio is a separate route with its own source playback and duration checks.
4. **Make the Reel in Video Engine.** Use the unstyled master as the presenter and dialogue source on a 1080 × 1920 sequence. Preserve the recorded delivery. Use the face-crossing and caption controls below.
5. **Review and deliver.** Play the actual edits with sound and check the Reel at phone size. Check the source duration, question pauses, caption legibility, occlusion, and what the viewer learns. Save the originals and verified lossless `_clean` copies using the existing delivery cleaner. Save the editable Reel package and private receipts with the project. Metadata cleanup establishes properties of the downloaded files. Publisher-side labeling is a separate operation.

## Reel controls

Author using the same revisioned timeline as the desktop preview and export. Set a portrait sequence’s `reel` field through `addSequence` or `setReel` with `presenterTrack` and `foregroundTrack` IDs. The foreground must be the upper video track. Use the exact same source asset on the continuous presenter track. Mark the conservative face bounds after crop and fit with `reelFace` on each presenter clip. The rectangle is normalized inside that clip’s placed picture. Include its full motion through the shot. Update the mark if the face or framing changes. Every frame counts, including the opening and close.

Use eligible opaque video plates with cover fit on the foreground track. Animate the relevant evidence through the marked face and into a readable composition. Inspect the UI state changes, including the result. Match them to the line. The gate checks that the foreground actually moves over the face for one to two seconds and then leaves it. An opacity-only reveal, a side animation, or a partly transparent plate cannot satisfy that interval. Verify the marked face and the perceived effect on the actual output.

The export gate checks every timeline frame for the 50% cap and the five-second limit between qualified crossings, including the first and last uncovered stretches. It uses the renderer’s placement and clip-relative transforms. The sequence stores the configuration, so CLI, desktop full-size export and worker render run the same check. Desktop users can select **Check Instagram Reel** in the sequence inspector. Use these CLI commands against the same revision.

```sh
video-engine reel-check EDIT.videoengine "Instagram Reel" --revision REVISION
video-engine render EDIT.videoengine "Instagram Reel" reel.mp4 --revision REVISION
video-engine captions EDIT.videoengine "Instagram Reel" reel.srt
video-engine package EDIT.videoengine delivery.videoengine --revision REVISION
```

Keep short captions on the editable caption track in normal placement. Reel render uses a fixed phone-safe band with centered high-contrast text and a two-line limit. Use phrase timing from the original master until a word-timed local treatment has passed motion review. The landscape mouth anchor belongs in Magic Edit. This Reel check does not measure automatic face tracking, pronunciation, visual payoff, or platform labeling.

Proxy previews allow inspection of in-progress edits. Use the Reel check and full-size export for the geometry receipt. Open the delivered cut itself for the final editorial review.
