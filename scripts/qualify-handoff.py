#!/usr/bin/env python3
"""Read the actual handoff with OpenTimelineIO v0.18.1 and check portable timing."""
import hashlib
import json
import math
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import uuid

import opentimelineio as otio


def run():
    engine = Path(sys.argv[1]).resolve()

    def invoke(*args):
        return json.loads(subprocess.check_output([str(engine), *map(str, args)]))

    def edit(root, state, edits):
        job = root.parent / "edits.json"
        job.write_text(json.dumps(edits))
        return invoke("edit", root, state["revision"], job)

    def reject(expected, root, sequence, destination):
        result = subprocess.run(
            [str(engine), "editorial-handoff", str(root), sequence, str(destination)],
            capture_output=True, text=True, check=False,
        )
        assert result.returncode and expected in result.stderr, result.stderr

    with tempfile.TemporaryDirectory(prefix="video-engine-handoff-") as temporary:
        scratch = Path(temporary)
        root = scratch / "Source project.videoengine"
        state = invoke("fixture", root)
        original = state["project"]["sequences"][0]
        sequence = dict(original, id=str(uuid.uuid4()), name="Interchange trial",
                        rate={"numerator": 30000, "denominator": 1001})
        picture, screen, dialogue, *titles = original["clips"]
        picture = dict(picture, start=25, duration=125, source=1.5)
        overlap = dict(dialogue, id=str(uuid.uuid4()), start=40, duration=50, source=2.0)
        sequence["clips"] = [picture, screen, dialogue, overlap, *titles]
        state = edit(root, state, [{"addSequence": {"_0": sequence}}])

        result = scratch / "Editorial handoff"
        receipt = invoke("editorial-handoff", root, sequence["name"], result, "--revision", state["revision"])
        assert int(receipt["revision"]) == state["revision"]
        original_timeline = (result / "timeline.otio").read_bytes()
        reject("already exists", root, sequence["name"], result)
        assert (result / "timeline.otio").read_bytes() == original_timeline

        moved = scratch / "Moved handoff"
        shutil.move(result, moved)
        timeline = otio.adapters.read_from_file(str(moved / "timeline.otio"))
        assert timeline.name == sequence["name"]
        assert math.isclose(timeline.duration().value, 350)
        assert math.isclose(timeline.duration().rate, 30000 / 1001)
        assert [track.kind for track in timeline.tracks] == ["Video", "Video", "Audio", "Audio"]
        assert [marker.marked_range.start_time.value for marker in timeline.tracks.markers] == [0, 300]

        video = timeline.tracks[0]
        assert isinstance(video[0], otio.schema.Gap)
        assert video[0].duration().value == 25
        assert video[1].source_range.duration.value == 125
        assert math.isclose(video[1].source_range.start_time.to_seconds(), 1.5)
        assert video[2].duration().value == 200
        assert video[1].metadata["video_engine"]["id"] == picture["id"]
        mix_lane = timeline.tracks[3]
        assert mix_lane[0].duration().value == 40
        assert mix_lane[1].duration().value == 50
        assert math.isclose(mix_lane[1].source_range.start_time.to_seconds(), 2.0)
        assert (moved / "captions.srt").read_bytes().count(b"-->") == len(titles)

        referenced = set()
        for clip in timeline.find_clips():
            media = moved / clip.media_reference.target_url
            assert hashlib.sha256(media.read_bytes()).hexdigest() == media.stem
            referenced.add(media.name)
        assert len(referenced) == 3
        assert {media.name for media in (moved / "Media").iterdir()} == referenced

        retimed = dict(picture, playbackRate=2)
        state = edit(root, state, [{"replace": {"_0": sequence["id"], "_1": retimed}}])
        rejected = scratch / "Retime rejection"
        reject("Bake the retimed clip", root, sequence["name"], rejected)
        assert not rejected.exists()
        assert not list(scratch.glob(".handoff-*"))
        print("OpenTimelineIO read the moved package and verified tracks, gaps, overlaps, source times, markers, captions, and media hashes.")


if __name__ == "__main__":
    run()
