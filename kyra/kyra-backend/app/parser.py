import json
import re

from pydantic import ValidationError

from app.schemas import Action, action_adapter

_FENCE = re.compile(r"```(?:json)?\s*(.*?)\s*```", re.DOTALL)


def parse_action(raw: str) -> Action:
    """Extract the first JSON object from raw model output and validate it.

    Tolerates markdown fences and surrounding prose. Raises ValueError if no
    valid action object is present.
    """
    text = raw.strip()
    match = _FENCE.search(text)
    if match:
        text = match.group(1).strip()

    decoder = json.JSONDecoder()
    for i, ch in enumerate(text):
        if ch != "{":
            continue
        try:
            data, _ = decoder.raw_decode(text[i:])
        except json.JSONDecodeError:
            continue
        try:
            return action_adapter.validate_python(data)
        except ValidationError:
            continue
    raise ValueError(f"no valid action JSON found in model output: {raw[:200]!r}")
