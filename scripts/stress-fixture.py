#!/usr/bin/env python3
"""Run a predictable multitrack fixture at a selected duration and report checked output."""
import argparse
import json
from pathlib import Path
import subprocess
from time import monotonic
import uuid

parser = argparse.ArgumentParser()
parser.add_argument("engine", type=Path)
parser.add_argument("destination", type=Path)
parser.add_argument("--seconds", type=int, default=90)
parser.add_argument("--full", action="store_true")
args = parser.parse_args()
if not 15 <= args.seconds <= 5400:
    parser.error("Choose a run from 15 seconds to 90 minutes.")

engine, destination = args.engine.resolve(), args.destination.resolve()
destination.mkdir(parents=True)
root = destination / "fixture.videoengine"

def invoke(*words):
    return json.loads(subprocess.check_output([str(engine), *map(str, words)]))

def uid():
    return str(uuid.uuid4()).upper()

state = invoke("fixture", root)
initial = state["project"]["sequences"][0]
source_video = [clip["asset"] for clip in initial["clips"][:2]]
source_audio = initial["clips"][2]["asset"]
sequence = uid()
tracks = [dict(id=uid(), name=f"{kind.title()} {index + 1}", role=kind, locked=False, enabled=True)
          for kind in ["video", "audio"] for index in range(8)]
tracks.append(dict(id=uid(), name="Chapter captions", role="caption", locked=False, enabled=True))

def item(track, asset, start, length, channel, phase, title=None):
    position = dict(x=(channel % 4) / 4, y=(channel // 4) / 2, width=.25, height=.5)
    if title is not None:
        position = dict(x=0, y=0, width=1, height=1)
    return {
        "id": uid(), "track": track["id"], "asset": asset, "text": title, "start": start, "duration": length,
        "source": ((phase + channel) % 4) * .75 if asset else 0, "playbackRate": 1,
        "gain": .11 if track["role"] == "audio" else 1,
        "appearance": {"frame": position, "crop": {"x":0, "y":0, "width":1, "height":1},
                       "fit":"cover", "opacity":1, "brightness":0, "contrast":1,
                       "saturation": .65 + .05 * (channel % 5) if track["role"] == "video" else 1,
                       "fadeIn":0, "fadeOut":0},
    }

limit = args.seconds * 25
clips, markers = [], []
for chapter, first in enumerate(range(0, limit, 250), start=1):
    duration = min(250, limit - first)
    markers.append({"id": uid(), "frame": first, "name": f"Chapter {chapter}", "kind": "chapter"})
    for index, track in enumerate(tracks[:-1]):
        asset = source_video[(chapter + index) % 2] if index < 8 else source_audio
        clips.append(item(track, asset, first, duration, index % 8, chapter))
    clips.append(item(tracks[-1], None, first, min(48, duration), 0, chapter, title=f"Calibration chapter {chapter}"))

command = destination / "timeline-edit.json"
command.write_text(json.dumps([{"addSequence": {"_0": {"id": sequence, "name": "Multitrack stress",
    "canvas": {"width": 1920, "height": 1080}, "rate": {"numerator": 25, "denominator": 1},
    "tracks": tracks, "clips": clips, "markers": markers}}}]))
state = invoke("edit", root, state["revision"], command, "--label", "Build multitrack qualification fixture")
started = monotonic()
request = ["render", root, sequence, destination / "result.mp4", "--scratch", destination / "scratch"]
if not args.full:
    request.append("--proxy")
report = invoke(*request)
report["wallSeconds"] = round(monotonic() - started, 3)
report["tracks"] = {"video": 8, "audio": 8, "caption": 1}
report["chapters"] = len(markers)
assert report["receipt"]["decodedFrames"] == limit
assert report["receipt"]["audioSamples"] == args.seconds * 48_000
(destination / "verification.json").write_text(json.dumps(report, indent=2) + "\n")
print(json.dumps(report, indent=2))
