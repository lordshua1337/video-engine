#!/usr/bin/env python3
"""Use the real loopback worker and engine to verify authorization and restart behavior."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import tempfile
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen
import uuid

PARSER = argparse.ArgumentParser()
PARSER.add_argument("engine", type=Path)
args = PARSER.parse_args()
engine = args.engine.resolve()

with tempfile.TemporaryDirectory(prefix="video-engine-worker-test-") as local:
    root = Path(local)
    fixture = root / "fixture"
    snapshot = json.loads(subprocess.check_output([engine, "fixture", fixture]))
    identity = snapshot["project"]["id"]
    revision = snapshot["revision"]
    sequence = snapshot["project"]["sequences"][0]["id"]
    workspace = root / "worker"
    (workspace / "projects").mkdir(parents=True)
    token = secrets.token_hex(32)
    credential = root / "token"
    fd = os.open(credential, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as file:
        file.write(token)
    fixture.rename(workspace / "projects" / identity)
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    base = f"http://127.0.0.1:{port}/v1"
    worker = None

    def request(path, data=None, authenticate=True, expected=200, raw=False):
        headers = {"Authorization": "Bearer " + token} if authenticate else {}
        body = None
        if data is not None:
            body = json.dumps(data).encode()
            headers["Content-Type"] = "application/json"
        req = Request(base + path, data=body, headers=headers)
        try:
            with urlopen(req, timeout=6) as response:
                content, code, response_headers = response.read(), response.status, response.headers
        except HTTPError as response:
            content, code, response_headers = response.read(), response.status, response.headers
            response.close()
        assert code == expected, (path, code, content[:250])
        return (content, response_headers) if raw else json.loads(content)

    def start():
        process = subprocess.Popen([engine, "worker", workspace, str(port), credential, "--scratch", root / "scratch", "--project", identity],
                                   stdout=subprocess.DEVNULL)
        for _ in range(50):
            if process.poll() is not None:
                raise AssertionError("Worker exited before accepting requests.")
            try:
                state = request("/health")
            except URLError:
                time.sleep(0.1)
            else:
                assert state["service"] == "video-engine"
                return process
        process.terminate()
        process.wait(timeout=10)
        raise AssertionError("Worker did not start.")

    def stop():
        if worker is not None and worker.poll() is None:
            worker.terminate()
            worker.wait(timeout=10)

    def submission(key, proxy=True):
        return {"project": identity, "revision": revision, "requestID": key,
                "render": {"sequence": sequence, "from": 0, "proxy": proxy, "encoder": "software"}}

    try:
        worker = start()
        request("/health", authenticate=False, expected=401)
        client = json.loads(subprocess.check_output([engine, "remote", base.removesuffix("/v1"),
                                                     credential, "get", "/v1/capabilities"]))
        assert "render.artifact" in client
        assert request("/projects/" + identity)["revision"] == revision
        request("/projects", {"name": "Outside the scope"}, expected=403)
        request("/projects/" + str(uuid.uuid4()), expected=404)
        request("/projects/" + identity + "/edits", {"base": revision - 1, "label": "Stale", "edits": [
            {"setEditorial": {"_0": {"brief": "x", "research": "", "script": "", "notes": ""}}}
        ]}, expected=409)
        key = str(uuid.uuid4()).upper()
        job = submission(key)
        assert request("/jobs", job, expected=202)["state"] == "queued"
        assert request("/jobs", job)["request"]["requestID"] == key
        request("/jobs", submission(key, proxy=False), expected=409)
        waiting = str(uuid.uuid4()).upper()
        request("/jobs", submission(waiting, proxy=False), expected=202)
        assert request(f"/jobs/{waiting}/cancel", {})["state"] == "canceled"
        for _ in range(120):
            status = request("/jobs/" + key)
            if status["state"] == "failed":
                raise AssertionError(status["message"])
            if status["state"] == "succeeded":
                break
            time.sleep(0.2)
        else:
            raise AssertionError("Render did not reach completion.")
        stop()
        worker = start()
        result, headers = request("/jobs/" + key + "/artifact", raw=True)
        assert hashlib.sha256(result).hexdigest() == headers["X-Artifact-SHA256"] == status["receipt"]["artifactSHA256"]
        delivered = root / "operator-delivery.mp4"
        client_result = json.loads(subprocess.check_output([engine, "remote", base.removesuffix("/v1"), credential,
                                                            "download", key, delivered]))
        assert hashlib.sha256(delivered.read_bytes()).hexdigest() == client_result["sha256"] == status["receipt"]["artifactSHA256"]
        assert request("/jobs/" + waiting)["state"] == "canceled"
        new = secrets.token_hex(32)
        credential.write_text(new + "\n")
        request("/health", expected=401)
        token = new
        assert request("/health")["service"] == "video-engine"
        print("Worker smoke passed: scoped authentication, stale edit, job replay, conflict, cancellation, restart, artifact hash, token rotation.")
    finally:
        stop()
