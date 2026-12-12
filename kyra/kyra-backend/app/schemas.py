from typing import Any, Literal

from pydantic import BaseModel, field_validator

# Exact strings from ./sample_data.jsonl (the only format the model was trained on).
SYSTEM_PROMPT = (
    "You are an edge-computed Android automation agent. "
    "Output a valid JSON action to fulfill the user task based on the UI tree."
)


class ActRequest(BaseModel):
    goal: str
    ui_tree: str
    history: list[dict[str, Any]] | None = None

    def user_prompt(self) -> str:
        prompt = f"Task: {self.goal}\nUI Tree:\n{self.ui_tree}"
        if self.history:
            lines = "\n".join(str(h) for h in self.history)
            prompt += f"\nHistory:\n{lines}"
        return prompt


class Action(BaseModel):
    # Every row in training_data.jsonl is CLICK; reject anything else until
    # a model is trained on other action types.
    action: Literal["CLICK"]
    target_node_id: str

    @field_validator("target_node_id", mode="before")
    @classmethod
    def _coerce_id(cls, v: Any) -> Any:
        return str(v) if isinstance(v, int) else v


class ActResponse(Action):
    latency_ms: float
    model: str


class HealthResponse(BaseModel):
    status: str
    model: str
    inference_ok: bool
