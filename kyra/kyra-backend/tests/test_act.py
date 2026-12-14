"""End-to-end check against a running server + Ollama.

Usage (from kyra-backend/):
    ./venv/bin/python -m app.main        # terminal 1 (or uvicorn app.main:app --host 0.0.0.0 --port 8000)
    ./venv/bin/python tests/test_act.py  # terminal 2
"""

import json
import sys
import time
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from app.parser import parse_action  # noqa: E402

BASE = "http://localhost:8000"

# Verbatim ui_tree from a training_data.jsonl row (contiguous ids 0-9).
LOGIN_TREE = "\n".join(
    [
        '<node id="0" res="mainLayout" clickable="true"></node>',
        '<button id="1" res="buttonRegister" clickable="true">Register</button>',
        '<button id="2" res="buttonLogin" clickable="true">Login</button>',
        '<button id="3" res="buttonRecovery" clickable="true">Recovery</button>',
        '<input id="4" res="userNameEditText" clickable="true"></input>',
        '<node id="5" res="userNameInfoTextView">4 – 16 letters or numbers</node>',
        '<input id="6" res="passwordEditText" clickable="true"></input>',
        '<node id="7" res="passwordInfoTextView">Minimum 6 characters long</node>',
        '<button id="8" res="cancelButton" clickable="true">Cancel</button>',
        '<button id="9" res="submitButton" clickable="true">Submit</button>',
    ]
)

CASES = [
    ("Click on Login", LOGIN_TREE, "2"),
    ("Click on Register", LOGIN_TREE, "1"),
]


def get(path):
    with urllib.request.urlopen(BASE + path, timeout=10) as r:
        return json.load(r)


def post_act(goal, tree):
    body = json.dumps({"goal": goal, "ui_tree": tree}).encode()
    req = urllib.request.Request(
        BASE + "/act", data=body, headers={"Content-Type": "application/json"}, method="POST"
    )
    with urllib.request.urlopen(req, timeout=180) as r:
        return json.load(r)


def main():
    # Parser self-checks (no server needed).
    assert parse_action('```json\n{"action":"CLICK","target_node_id":3}\n```').target_node_id == "3"
    assert parse_action('x {"action": "CLICK", "target_node_id": "7"} y').target_node_id == "7"
    typed = parse_action('{"action": "TYPE", "text": "hi", "target_node_id": "3"}')
    assert typed.action == "TYPE" and typed.text == "hi" and typed.submit is True
    assert parse_action('{"action": "COMPLETE"}').action == "COMPLETE"
    print("parser self-checks OK")

    health = get("/health")
    print("health:", health)
    assert health["status"] == "ok" and health["inference_ok"], health

    for goal, tree, expected_id in CASES:
        t = time.perf_counter()
        resp = post_act(goal, tree)
        wall = (time.perf_counter() - t) * 1000
        print(f"{goal!r} -> {resp} (wall {wall:.0f} ms)")
        assert resp["action"] == "CLICK", resp
        assert resp["target_node_id"] == expected_id, resp
        assert f'id="{expected_id}"' in tree

    print("test_act: ALL PASS")


if __name__ == "__main__":
    main()
