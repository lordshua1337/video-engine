#!/usr/bin/env python3
"""Exercise local speech inference, phrase search, and captions on a real engine revision."""
import argparse
import hashlib
import json
import math
from pathlib import Path
import subprocess
import tempfile
import uuid

p = argparse.ArgumentParser()
p.add_argument("engine", type=Path)
p.add_argument("whisper", type=Path)
p.add_argument("model", type=Path)
args = p.parse_args()
engine, whisper, model = [part.resolve() for part in (args.engine, args.whisper, args.model)]

def call(*words):
    return json.loads(subprocess.check_output([str(engine), *map(str, words)]))

with tempfile.TemporaryDirectory(prefix="video-engine-speech-smoke-") as dirname:
    root = Path(dirname)
    source = root / "Qualification read.aiff"
    subprocess.check_call(["/usr/bin/say", "-r", "125", "-o", str(source),
                           "A payment control should be judged by what happens when a request crosses the limit."])
    transcript = root / "transcript.json"
    print(call("transcribe", source, whisper, model, transcript))
    data = json.loads(transcript.read_text())
    assert data["sourceSHA256"] == hashlib.sha256(source.read_bytes()).hexdigest()
    match = call("find-phrase", transcript, "payment control")
    assert len(match) == 1 and match[0]["endMilliseconds"] > match[0]["startMilliseconds"]
    project = root / "fixture.videoengine"
    state = call("create", project, "Qualification read")
    state = call("import", project, source, "--origin", "generated")
    sequence = state["project"]["sequences"][0]
    audio_track = next(track["id"] for track in sequence["tracks"] if track["role"] == "audio")
    text_track = next(track["id"] for track in sequence["tracks"] if track["role"] == "caption")
    audio = state["project"]["assets"][data["sourceSHA256"]]
    clip = str(uuid.uuid4()).upper()
    edits = [{
        "insert": {
            "_0": sequence["id"],
            "_1": {"id": clip, "track": audio_track, "asset": audio["id"], "start": 25,
                   "duration": math.floor(audio["duration"] * 25), "source": 0, "playbackRate": 1, "gain": 1,
                   "appearance": {
                       "frame":{"x":0,"y":0,"width":1,"height":1}, "crop":{"x":0,"y":0,"width":1,"height":1},
                       "fit":"contain", "opacity":1,"brightness":0,"contrast":1,"saturation":1,"fadeIn":0,"fadeOut":0,
                   }}
        }
    }]
    commands = root / "commands.json"
    commands.write_text(json.dumps(edits))
    output = call("edit", project, state["revision"], commands)
    revised = call("captions-from", project, sequence["id"], clip, transcript, text_track, "--base", output["revision"])
    captions = [part for part in revised["project"]["sequences"][0]["clips"] if part["track"] == text_track]
    assert captions and captions[0]["start"] == 25, captions
    assert "payment control" in captions[0]["text"].lower()
    receipt = call("render", project, sequence["id"], root / "proof.mp4", "--proxy", "--scratch", root / "scratch")
    assert receipt["receipt"]["decodedFrames"] == 25 + math.floor(audio["duration"] * 25)
    print("Local speech, phrase search, timed editable captions, and rendered caption fixture verified.")
