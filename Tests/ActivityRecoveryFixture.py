"""격리된 IPC 복구 검사. 첫 스냅샷을 누락시켜 실제 재구독 주기만큼 기다린다.

python3 Tests/ActivityRecoveryFixture.py build/ActivityRecoveryChecks
"""
from contextlib import closing
import json
from pathlib import Path
import socket
import sqlite3
import struct
import subprocess
import sys
import tempfile
import time

THREAD = "00000000-0000-4000-8000-000000000001"
OWNER = ("fixture-user", "fixture-account")


def seed(home):
    with closing(sqlite3.connect(home / "state_5.sqlite")) as database:
        database.execute("""CREATE TABLE threads (
            id TEXT PRIMARY KEY, archived INTEGER, recency_at_ms INTEGER,
            creator_user_id TEXT, creator_account_id TEXT,
            source TEXT, history_mode TEXT, originator TEXT, updated_at INTEGER, rollout_path TEXT
        )""")
        # 첫 행만 사용자와 워크스페이스가 모두 일치하고 보관되지 않았다.
        owners = [(*OWNER, 0), ("other-user", OWNER[1], 0),
                  (OWNER[0], "other-account", 0), (*OWNER, 1)]
        for i, (user, account, archived) in enumerate(owners, 1):
            database.execute("""INSERT INTO threads VALUES (?, ?, ?, ?, ?,
                'vscode', 'paginated', 'Codex Desktop', ?, NULL)""",
                (THREAD[:-1] + str(i), archived, i, user, account, int(time.time())))
        database.commit()


def exercise(client):
    def send(message):
        body = json.dumps(message).encode()
        client.sendall(struct.pack("<I", len(body)) + body)

    with client.makefile("rb") as stream:
        def receive():
            size, = struct.unpack("<I", stream.read(4))
            return json.loads(stream.read(size))

        client.settimeout(8)
        request = receive()
        assert request["type"] == "request" and request["method"] == "initialize"
        send({"type": "response", "method": "initialize", "requestId": request["requestId"],
              "result": {"clientId": "fixture-client"}})
        print("IPC initialized", flush=True)
        started = time.monotonic()
        # 첫 응답을 보내지 않고 모니터가 스스로 구독을 해제하고 다시 요청할 때까지 기다린다.
        for phase, following in [("subscribe", True), ("unsubscribe", False), ("resubscribe", True)]:
            try:
                frame = receive()
            except socket.timeout:
                raise SystemExit(f"Timed out waiting for {phase}")
            assert frame["method"] == "thread-stream-following-changed"
            params = frame["params"]
            assert params["conversationId"] == THREAD and params["hostId"] == "local", "Unexpected subscription"
            assert params["following"] is following
            elapsed = time.monotonic() - started
            print(f"follow={following} after {elapsed:.2f}s", flush=True)
            if phase == "resubscribe":
                assert 1.9 <= elapsed < 10, "A lost first response needs one bounded early retry"
            client.settimeout(10)

        thread = {"hostId": "local", "conversationId": THREAD}
        started_ms = int(time.time() * 1000)
        for revision, runtime, status in [(1, "active", "inProgress"), (2, "idle", "completed")]:
            turn = {"turnId": "fixture-turn", "status": status, "turnStartedAtMs": started_ms}
            state = {"title": "Fixture", "updatedAt": time.time(), "hasUnreadTurn": runtime == "idle",
                     "threadRuntimeStatus": {"type": runtime},
                     "turnHistory": {"history": {"entitiesByKey": {"t": turn}}}}
            change = {"type": "snapshot", "revision": revision, "conversationState": state}
            send({"type": "broadcast", "method": "thread-stream-state-changed", "version": 13,
                  "sourceClientId": "fixture-owner", "params": {**thread, "change": change}})
        send({"type": "broadcast", "method": "thread-read-state-changed", "version": 3,
              "params": {**thread, "hasUnreadTurn": False}})


def main(executable):
    with tempfile.TemporaryDirectory(prefix="pluscodex-activity-recovery.", dir="/tmp") as directory, \
            socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as server:
        home = Path(directory).resolve()
        seed(home)
        (home / "ipc").mkdir()
        server.bind(str(home / "ipc/ipc.sock"))
        server.listen(1)
        server.settimeout(8)
        env = {key: str(home) for key in ("CODEX_HOME", "HOME", "CFFIXED_USER_HOME", "TMPDIR")}
        process = subprocess.Popen([str(executable.resolve())], cwd=home, env=env)
        client = None
        try:
            client, _ = server.accept()
            exercise(client)
            if process.wait(timeout=5) != 0:
                raise SystemExit("ActivityRecoveryChecks failed")
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()
            if client:
                client.close()


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    main(Path(sys.argv[1]))
