#!/usr/bin/env python3
"""Interrupt a synthetic render and compare the completed retry to its cold control."""
import hashlib
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time


def run():
    engine = Path(sys.argv[1]).resolve()
    fixture = Path(sys.argv[2]).resolve()
    sequence = sys.argv[3]

    def invoke(*args):
        return json.loads(subprocess.check_output([engine, *args]))

    state = invoke("inspect", fixture)
    assets = state["project"]["assets"]
    assert assets and all(asset["origin"] == "simulation" for asset in assets.values())

    with tempfile.TemporaryDirectory(prefix="video-engine-resume-") as temporary:
        scratch = Path(temporary)
        control_path = scratch / "control.mp4"
        resumed_path = scratch / "resumed.mp4"

        def command(destination, cache):
            return [engine, "render", fixture, sequence, destination, "--revision",
                    str(state["revision"]), "--proxy", "--scratch", cache]

        resume_cache = scratch / "resume"
        with (scratch / "interrupted.log").open("w") as log:
            process = subprocess.Popen(command(resumed_path, resume_cache), stdout=log, stderr=log,
                                       start_new_session=True)
            try:
                deadline = time.monotonic() + 60
                completed = []
                while time.monotonic() < deadline and process.poll() is None:
                    completed = list((resume_cache / "segments").glob("*/receipt.json"))
                    if completed:
                        break
                    time.sleep(0.01)
                assert completed, "No complete segment was committed before interrupt."
                os.killpg(process.pid, signal.SIGKILL)
                assert process.wait(timeout=10) == -signal.SIGKILL
            finally:
                if process.poll() is None:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.wait(timeout=10)
        assert not resumed_path.exists()
        resumed = json.loads(subprocess.check_output(command(resumed_path, resume_cache)))["receipt"]
        control = json.loads(subprocess.check_output(command(control_path, scratch / "cold")))["receipt"]
        assert resumed["cacheHits"] >= len(completed) and control["cacheHits"] == 0
        assert resumed["decodedFrames"] == control["decodedFrames"]
        assert resumed["audioSamples"] == control["audioSamples"]
        artifacts = [hashlib.sha256(path.read_bytes()).hexdigest() for path in (resumed_path, control_path)]
        assert artifacts[0] == resumed["artifactSHA256"] == control["artifactSHA256"] == artifacts[1]
        print(json.dumps({
            "interrupted_after_receipts": len(completed),
            "resumed_cache_hits": resumed["cacheHits"],
            "decoded_frames": resumed["decodedFrames"],
            "timeline_audio_samples": resumed["audioSamples"],
            "matching_artifact_sha256": artifacts[0],
        }, indent=2))


if __name__ == "__main__":
    run()
