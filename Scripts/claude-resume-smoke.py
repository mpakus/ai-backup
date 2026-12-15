"""Create a synthetic Claude Code chat and test recovery against a loopback model."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import threading
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


SOURCE_PROMPT = "AI_BACKUP_SOURCE_QUESTION_7D42"
SOURCE_REPLY = "AI_BACKUP_SOURCE_ANSWER_7D42 café"
BOOTSTRAP_PROMPT = "AI_BACKUP_BOOTSTRAP_QUESTION_7D42"
BOOTSTRAP_REPLY = "AI_BACKUP_BOOTSTRAP_ANSWER_7D42"
CONTROL_PROMPT = "AI_BACKUP_CONTROL_QUESTION_7D42"
CONTROL_REPLY = "AI_BACKUP_CONTROL_ANSWER_7D42"
FIRST_PROMPT = "AI_BACKUP_RESUMED_QUESTION_7D42"
FIRST_REPLY = "AI_BACKUP_RESUMED_ANSWER_7D42"
SECOND_PROMPT = "AI_BACKUP_REOPENED_QUESTION_7D42"
SECOND_REPLY = "AI_BACKUP_REOPENED_ANSWER_7D42"
REPLIES = dict(zip(
    [BOOTSTRAP_PROMPT, SOURCE_PROMPT, CONTROL_PROMPT, FIRST_PROMPT, SECOND_PROMPT],
    [BOOTSTRAP_REPLY, SOURCE_REPLY, CONTROL_REPLY, FIRST_REPLY, SECOND_REPLY],
))


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


class Model(BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def do_POST(self):
        if self.path.split("?")[0] != "/v1/messages":
            self.send_error(404)
            return
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        history = [
            (turn["role"], block["text"])
            for turn in body.get("messages", [])
            for block in (
                [{"type": "text", "text": turn["content"]}]
                if isinstance(turn["content"], str) else turn["content"]
            )
            if block.get("type") == "text"
        ]
        last = next((
            marker for role, text in reversed(history) if role == "user"
            for marker in REPLIES if re.search(r"\b" + marker + r"\b", text)
        ), None)
        if not last:
            self.send_error(400, "Only synthetic fixture prompts are accepted.")
            return
        # Claude can append a system reminder to the same text block as the user prompt.
        self.server.histories[last] = [
            (role, text.split("<system-reminder>", 1)[0].strip()) for role, text in history
        ]
        message = {
            "id": "msg_fixture_" + uuid.uuid4().hex, "type": "message", "role": "assistant",
            "model": body["model"], "content": [], "stop_reason": None, "stop_sequence": None,
            "usage": {"input_tokens": 10, "output_tokens": 0},
        }
        result = {"type": "text", "text": REPLIES[last]}
        if body.get("stream"):
            events = [
                ("message_start", {"message": message}),
                ("content_block_start", {"index": 0, "content_block": {"type": "text", "text": ""}}),
                ("content_block_delta", {"index": 0, "delta": dict(result, type="text_delta")}),
                ("content_block_stop", {"index": 0}),
                ("message_delta", {"delta": {"stop_reason": "end_turn", "stop_sequence": None},
                                   "usage": {"output_tokens": 12}}),
                ("message_stop", {}),
            ]
            payload = "".join(
                f"event: {event}\ndata: {json.dumps(dict(data, type=event))}\n\n"
                for event, data in events
            ).encode()
            content_type = "text/event-stream"
        else:
            message.update(content=[result], stop_reason="end_turn")
            payload = json.dumps(message).encode()
            content_type = "application/json"
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


def run_turn(profile, workspace, server, prompt, session_flags):
    env = {
        "PATH": os.environ["PATH"],
        "LANG": "en_US.UTF-8",
        "CLAUDE_CONFIG_DIR": str(profile),
        "ANTHROPIC_BASE_URL": f"http://127.0.0.1:{server.server_port}",
        "ANTHROPIC_API_KEY": "synthetic-loopback-key",
        "DISABLE_AUTOUPDATER": "1",
        "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
    }
    args = [
        "rtk", "proxy", "claude", "--bare", "--print", "--output-format", "json",
        "--model", "sonnet", "--tools", "", "--strict-mcp-config", *session_flags, prompt,
    ]
    call = subprocess.run(args, cwd=workspace, env=env, text=True, capture_output=True, timeout=25)
    if call.returncode != 0:
        raise RuntimeError(f"Claude Code exited {call.returncode}: {call.stderr[-300:]} {call.stdout[-1200:]}")
    parsed = json.loads(call.stdout)
    check(not parsed.get("is_error") and parsed["result"] == REPLIES[prompt], "Unexpected Claude result")
    return parsed["session_id"]


def prepare(root, server):
    root.mkdir(mode=0o700)
    workspace = root / "workspace"
    workspace.mkdir()
    for name in ("backups", "exports"):
        (root / name).mkdir()
    session = str(uuid.uuid4())
    profile = root / "source"
    check(run_turn(profile, workspace, server, BOOTSTRAP_PROMPT, ["--session-id", session]) == session,
          "Claude created a different session ID")
    check(run_turn(profile, workspace, server, SOURCE_PROMPT, ["--resume", session]) == session,
          "Claude resumed a different source session")
    source, = (profile / "projects").glob(f"*/{session}.jsonl")
    rows = [json.loads(line) for line in source.read_text().splitlines()]
    check(any(row.get("type") == "user" and SOURCE_PROMPT in json.dumps(row.get("message")) for row in rows),
          "Claude did not persist the source follow-up in the transcript")
    desktop = root / "claude-code-sessions" / "fixture-account" / "fixture-profile"
    desktop.mkdir(parents=True)
    (desktop / "fixture.json").write_text(json.dumps({
        "sessionId": "fixture-desktop", "cliSessionId": session, "cwd": str(workspace),
        "title": "Synthetic Claude GUI recovery", "isArchived": True,
    }))
    (root / "fixture.json").write_text(json.dumps({
        "id": session, "slug": source.parent.name, "sha256": hashlib.sha256(source.read_bytes()).hexdigest(),
    }))
    print(f"Prepared real Claude Code transcript in {profile / 'projects'}")


def resume(root, server, transcript):
    fixture = json.loads((root / "fixture.json").read_text())
    source = transcript.read_bytes()
    check(hashlib.sha256(source).hexdigest() == fixture["sha256"], "Restored native bytes differ from source")
    session = str(uuid.UUID(fixture["id"]))
    slug = re.sub("[^A-Za-z0-9]", "-", str(root / "workspace"))
    check(fixture["slug"] == slug, "Unexpected project mapping for this fixture")
    destination = root / "destination"
    destination.mkdir(mode=0o700)
    workspace = root / "workspace"
    control = str(uuid.uuid4())
    check(run_turn(destination, workspace, server, CONTROL_PROMPT, ["--session-id", control]) == control,
          "Claude created a different control ID")
    project = destination / "projects" / slug
    control_path = project / f"{control}.jsonl"
    control_before = control_path.read_bytes()
    installed = project / f"{session}.jsonl"
    check(not installed.exists(), "Destination already contains the source chat")
    with installed.open("xb") as stream:
        stream.write(source)
    check(run_turn(destination, workspace, server, FIRST_PROMPT, ["--resume", session]) == session,
          "Claude resumed a different session")
    first = server.histories[FIRST_PROMPT]
    check(all(turn in first for turn in [("user", SOURCE_PROMPT), ("assistant", SOURCE_REPLY)]),
          "Claude omitted the recovered history")
    check(run_turn(destination, workspace, server, SECOND_PROMPT, ["--resume", session]) == session,
          "Claude reopened a different session")
    second = server.histories[SECOND_PROMPT]
    expected = [("user", SOURCE_PROMPT), ("assistant", SOURCE_REPLY),
                ("user", FIRST_PROMPT), ("assistant", FIRST_REPLY), ("user", SECOND_PROMPT)]
    actual = [(role, marker) for role, text in second
              for marker in re.findall(r"AI_BACKUP_[A-Z0-9_]+(?: café)?", text)
              if (role, marker) in expected]
    check(actual == expected, f"Claude reopened incomplete or reordered history: {actual!r}")
    check(SECOND_REPLY in installed.read_text(), "The second reply was not persisted")
    check(control_path.read_bytes() == control_before, "The unrelated control chat changed")
    print("Claude Code resumed the recovered ID, sent original context to loopback, persisted both follow-ups, and preserved the control chat.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("--resume-from", type=Path, help="original transcript bytes from the verified backup")
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", 0), Model) as model:
        model.histories = {}
        thread = threading.Thread(target=model.serve_forever, daemon=True)
        thread.start()
        try:
            if args.resume_from:
                resume(args.root.resolve(), model, args.resume_from)
            else:
                prepare(args.root.resolve(), model)
        finally:
            model.shutdown()
            thread.join()
