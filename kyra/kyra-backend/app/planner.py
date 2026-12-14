"""LLM intent planner for POST /plan.

kyra-qwen35 is fine-tuned for /act (UI tree -> CLICK), so planner output is
pinned to valid JSON with Ollama's structured `format` schema (PlanResponse).
"""

import json
import time

import httpx
from pydantic import ValidationError

from app.schemas import PlanResponse

PLANNER_SYSTEM_PROMPT = """You are an intent planner for an Android automation agent.
Parse the user's request into JSON with fields: intent_type, target_app, query, sub_goal.
- intent_type is one of: open_app, media_play, media_search, web_search, ui_task.
- target_app: clean app display name (e.g. "Spotify", "Chrome", "Settings") or null.
- query: the song/video/search term or null.
- sub_goal: cleaned remaining goal for a UI-tree agent, or null if no further UI action is needed.

Examples:
User: "Open Chrome"
{"intent_type": "open_app", "target_app": "Chrome", "query": null, "sub_goal": null}

User: "Play malar song in spotify"
{"intent_type": "media_play", "target_app": "Spotify", "query": "malar song", "sub_goal": "Play malar song"}

User: "Open spotify and search for malar song"
{"intent_type": "media_search", "target_app": "Spotify", "query": "malar song", "sub_goal": "Search for malar song"}

User: "Search for today's weather"
{"intent_type": "web_search", "target_app": null, "query": "today's weather", "sub_goal": null}

User: "Turn on mobile data"
{"intent_type": "ui_task", "target_app": "Settings", "query": null, "sub_goal": "Turn on mobile data"}

Output ONLY the JSON object, no other text."""


# Hand-built (not model_json_schema-derived): all keys required so the model
# always emits query/sub_goal, and maxLength bounds stop the fine-tuned model
# from rambling inside string fields (grammar closes the JSON cleanly).
_FORMAT_SCHEMA = {
    "type": "object",
    "properties": {
        "intent_type": {
            "type": "string",
            "enum": ["open_app", "media_play", "media_search", "web_search", "ui_task"],
        },
        "target_app": {"type": ["string", "null"], "maxLength": 30},
        "query": {"type": ["string", "null"], "maxLength": 80},
        "sub_goal": {"type": ["string", "null"], "maxLength": 120},
    },
    "required": ["intent_type", "target_app", "query", "sub_goal"],
}


def _clean(value: str | None) -> str | None:
    """Safety net: drop parenthetical rambling the model appends to names."""
    if not value:
        return None
    cleaned = value.split("(")[0].strip().strip(".,").strip()
    return cleaned or None


async def generate_plan(
    client: httpx.AsyncClient, base_url: str, model: str, prompt: str
) -> PlanResponse:
    start = time.perf_counter()
    resp = await client.post(
        f"{base_url}/api/chat",
        json={
            "model": model,
            "stream": False,
            "think": False,
            "keep_alive": "30m",
            "format": _FORMAT_SCHEMA,
            "messages": [
                {"role": "system", "content": PLANNER_SYSTEM_PROMPT},
                {"role": "user", "content": prompt},
            ],
            "options": {"temperature": 0.0, "num_ctx": 2048, "num_predict": 256},
        },
    )
    resp.raise_for_status()
    raw = resp.json()["message"]["content"]
    try:
        data = json.loads(raw)
        plan = PlanResponse.model_validate(data)
    except (json.JSONDecodeError, ValidationError) as e:
        raise ValueError(f"planner returned invalid JSON: {raw[:200]!r}") from e
    plan.target_app = _clean(plan.target_app)
    plan.query = _clean(plan.query)
    plan.sub_goal = _clean(plan.sub_goal)
    plan.latency_ms = (time.perf_counter() - start) * 1000
    return plan
