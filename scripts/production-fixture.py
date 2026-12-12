#!/usr/bin/env python3
"""Assemble an editable short using a labeled B-roll plate and scratch dialogue."""
import argparse
import hashlib
import json
import math
from pathlib import Path
import subprocess
import uuid

parser = argparse.ArgumentParser()
parser.add_argument("engine", type=Path)
parser.add_argument("plate", type=Path)
parser.add_argument("destination", type=Path)
args = parser.parse_args()
engine, plate, output = args.engine.resolve(), args.plate.resolve(), args.destination.resolve()
output.mkdir(parents=True)
root = output / "project.videoengine"
temporary = output / "inputs"
temporary.mkdir()

script = [
    "A payment control should be judged by what happens when a request crosses the limit.",
    "Here is a controlled test. The request is two hundred dollars. The refund limit is fifty.",
    "First, the system records the request. Then it blocks the payment and routes the request for a person to review.",
    "That order matters. A review queue helps only if the money stays put while someone checks the request.",
    "So look at the paid field. It still says zero. The record tells you what happened, and the rule stops the money from moving.",
    "If the screen showed only a warning, I would still want to see what actually happened to the payment.",
    "For this test, the answer is visible. A human gets a decision to make. The payment is held until they make it.",
    "That is the difference I would want to see when reviewing any workflow that can move money.",
]

def run(*argv):
    return subprocess.check_output([str(word) for word in argv])

def invoke(*argv):
    return json.loads(run(engine, *argv))

def uid():
    return str(uuid.uuid4()).upper()

def clip(track, start, duration, **fields):
    return dict(id=uid(), track=track, start=start, duration=duration, source=0, playbackRate=1, gain=1,
                appearance=dict(frame=dict(x=0, y=0, width=1, height=1),
                                crop=dict(x=0, y=0, width=1, height=1), fit="contain", opacity=1,
                                brightness=0, contrast=1, saturation=1, fadeIn=0, fadeOut=0), **fields)

snapshot = invoke("create", root, "Controlled refund test")
seq = snapshot["project"]["sequences"][0]
picture, support, dialogue, captions = (row["id"] for row in seq["tracks"])

snapshot = invoke("import", root, plate, "--origin", "simulation", "--credit", "Supplied B-Roll Studio labeled local test")
plate_id = hashlib.sha256(plate.read_bytes()).hexdigest()
lines = []
cursor = 0
for number, line in enumerate(script):
    path = temporary / f"Scratch narration {number + 1}.aiff"
    run("/usr/bin/say", "-r", "128", "-o", path, line)
    timing = run("ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path)
    frames = math.floor(float(timing) * 25)
    snapshot = invoke("import", root, path, "--origin", "generated", "--credit", "Local macOS scratch narration")
    asset = hashlib.sha256(path.read_bytes()).hexdigest()
    lines.append((cursor, frames, asset, line))
    cursor += frames + (22 if number in {1, 4} else 12)

captions_payload = []
edits = [{"setEditorial": {"_0": {
    "brief": "Explain the difference between flagging a payment and preventing it. Demonstrate one recorded controlled test.",
    "research": "Illustration from the supplied B-Roll Studio local refund fixture. The script describes the visible test, without inferring a real organization or product.",
    "script": "\n".join(script),
    "notes": "Fixture for operator handoff and delivery. It uses local scratch speech and one screen simulation. Speech and cues are editable.",
}}}]

for index, (start, duration, asset, line) in enumerate(lines):
    edits.append({"insert": {"_0": seq["id"], "_1": clip(dialogue, start, duration, asset=asset)}})
    words = line.split()
    spans = [words[i:i + 6] for i in range(0, len(words), 6)]
    consumed = 0
    for text in spans:
        left = round(duration * consumed / len(words))
        consumed += len(text)
        right = round(duration * consumed / len(words))
        captions_payload.append(clip(captions, start + left, right - left, text=" ".join(text)))

# The supplied plate advances through the evidence. Other beats hold the exact
# initial or final state through an imported still.
for name, seconds in [("Requested amount and limit", 0.35), ("Blocked and routed outcome", 7.80)]:
    image = temporary / (name + ".png")
    run("ffmpeg", "-v", "error", "-ss", seconds, "-i", plate, "-frames:v", 1, "-update", 1, image)
    snapshot = invoke("import", root, image, "--origin", "simulation", "--credit", "Frame from the controlled screen test")
    if seconds < 1:
        before = hashlib.sha256(image.read_bytes()).hexdigest()
    else:
        after = hashlib.sha256(image.read_bytes()).hexdigest()

reveal = lines[2][0] - 8
plate_frames = math.floor(float(run("ffprobe", "-v", "error", "-show_entries", "format=duration",
                                    "-of", "csv=p=0", plate)) * 25)
final = lines[-1][0] + lines[-1][1] + 35
visuals = [clip(picture, 0, reveal, asset=before), clip(picture, reveal, plate_frames, asset=plate_id),
           clip(picture, reveal + plate_frames, final - reveal - plate_frames, asset=after)]
for visual in visuals:
    visual["appearance"]["frame"] = dict(x=.1, y=.025, width=.8, height=.77)
    edits.append({"insert": {"_0": seq["id"], "_1": visual}})
for caption in captions_payload:
    edits.append({"insert": {"_0": seq["id"], "_1": caption}})
for time, name in [(0, "The control"), (reveal, "Controlled test runs"), (reveal + plate_frames, "Recorded outcome")]:
    edits.append({"addMarker": {"_0": seq["id"], "_1": dict(id=uid(), frame=time, name=name, kind="cue")}})
variant = uid()
edits.append({"branch": {"_0": seq["id"], "_1": "Portrait proof", "_2": variant, "_3": {"width":1080,"height":1920}}})
for visual in visuals:
    visual["appearance"]["frame"] = dict(x=.05, y=.09, width=.9, height=.57)
    edits.append({"replace": {"_0": variant, "_1": visual}})
commands = output / "edit.json"
commands.write_text(json.dumps(edits, indent=2))
working = invoke("edit", root, snapshot["revision"], commands, "--label", "Edit and time the controlled test")
print(f"Fixture revision {working['revision']}, {final / 25:.2f} seconds", flush=True)
for name, base in [("Main sequence", "Landscape"), ("Portrait proof", "Portrait")]:
    receipt = invoke("render", root, name, output / (base + ".mp4"), "--proxy", "--scratch", output / "scratch")
    (output / (base + "-receipt.json")).write_text(json.dumps(receipt["receipt"], indent=2))
    invoke("captions", root, name, output / (base + ".srt"))
    print(f"{base}: {receipt['receipt']['decodedFrames']} checked frames", flush=True)
