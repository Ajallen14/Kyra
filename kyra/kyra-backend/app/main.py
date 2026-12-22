import re
import time
from contextlib import asynccontextmanager

import httpx
import uvicorn
from fastapi import FastAPI, HTTPException, Request

from app import inference
from app.config import settings
from app.parser import parse_action
from app.planner import generate_plan
from app.schemas import (
    SYSTEM_PROMPT,
    ActRequest,
    ActResponse,
    HealthResponse,
    PlanRequest,
    PlanResponse,
)


@asynccontextmanager
async def lifespan(app: FastAPI):
    app.state.client = httpx.AsyncClient(timeout=settings.inference_timeout_seconds)
    # Pre-compile the /plan JSON-schema grammar now (~5s) so the first phone
    # request doesn't pay for it. Best-effort: /plan still works cold.
    try:
        await generate_plan(
            app.state.client,
            settings.inference_base_url,
            settings.model_name,
            "open Chrome",
        )
    except Exception:
        pass
    yield
    await app.state.client.aclose()


app = FastAPI(title="Kyra inference backend", lifespan=lifespan)


@app.get("/health", response_model=HealthResponse)
async def health(request: Request):
    ok = await inference.is_available(request.app.state.client, settings.inference_base_url, settings.model_name)
    return HealthResponse(status="ok", model=settings.model_name, inference_ok=ok)


@app.post("/act", response_model=ActResponse)
async def act(payload: ActRequest, request: Request):
    start = time.perf_counter()
    try:
        raw = await inference.chat(
            request.app.state.client,
            settings.inference_base_url,
            settings.model_name,
            SYSTEM_PROMPT,
            payload.user_prompt(),
        )
    except httpx.HTTPError as e:
        raise HTTPException(status_code=502, detail=f"inference backend error: {e}") from e

    try:
        action = parse_action(raw)
    except ValueError as e:
        raise HTTPException(status_code=502, detail=str(e)) from e

    # Only validate target_node_id for actions that carry one.
    target_id = getattr(action, "target_node_id", None)
    if target_id is not None and action.action in ("CLICK", "LONG_PRESS", "TYPE"):
        if not re.search(rf'id="{re.escape(target_id)}"', payload.ui_tree):
            raise HTTPException(
                status_code=502,
                detail=f"model returned target_node_id {target_id!r} not present in ui_tree",
            )

    return ActResponse(
        **action.model_dump(),
        latency_ms=(time.perf_counter() - start) * 1000,
        model=settings.model_name,
    )


@app.post("/plan", response_model=PlanResponse)
async def plan(payload: PlanRequest, request: Request):
    try:
        return await generate_plan(
            request.app.state.client,
            settings.inference_base_url,
            settings.model_name,
            payload.prompt,
        )
    except httpx.HTTPError as e:
        raise HTTPException(status_code=502, detail=f"inference backend error: {e}") from e
    except ValueError as e:
        raise HTTPException(status_code=502, detail=str(e)) from e


if __name__ == "__main__":
    uvicorn.run("app.main:app", host=settings.host, port=settings.port)
