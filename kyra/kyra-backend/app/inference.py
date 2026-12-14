"""Async client for the inference backend (Ollama today, Modal later).

Swap contract lives here only: POST {INFERENCE_BASE_URL}/api/chat with
{model, messages, options}. Point .env at a Modal endpoint exposing the same
shape and nothing else changes.
"""

import httpx

# Mirrors the Modelfile parameters so behaviour is identical if the endpoint
# is ever a bare llama-server/Modal deployment without a Modelfile.
OPTIONS = {"temperature": 0.2, "top_p": 0.9, "num_ctx": 4096}


async def chat(client: httpx.AsyncClient, base_url: str, model: str, system: str, user: str) -> str:
    resp = await client.post(
        f"{base_url}/api/chat",
        json={
            "model": model,
            "stream": False,
            "think": False,
            "keep_alive": "30m",
            "messages": [
                {"role": "system", "content": system},
                {"role": "user", "content": user},
            ],
            "options": OPTIONS,
        },
    )
    resp.raise_for_status()
    return resp.json()["message"]["content"]


async def is_available(client: httpx.AsyncClient, base_url: str, model: str) -> bool:
    try:
        resp = await client.get(f"{base_url}/api/tags", timeout=5.0)
        resp.raise_for_status()
    except httpx.HTTPError:
        return False
    names = [m.get("name", "") for m in resp.json().get("models", [])]
    return any(n == model or n.startswith(model + ":") for n in names)
