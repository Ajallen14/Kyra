from typing import Annotated, Any, Literal, Union

from pydantic import BaseModel, Field, TypeAdapter, field_validator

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


class ClickAction(BaseModel):
    # The only action in training_data.jsonl; target_node_id is required.
    action: Literal["CLICK"]
    target_node_id: str

    @field_validator("target_node_id", mode="before")
    @classmethod
    def _coerce_id(cls, v: Any) -> Any:
        return str(v) if isinstance(v, int) else v


class CompleteAction(BaseModel):
    # Terminal action: goal achieved, nothing to execute. DONE is an alias.
    # NOTE: the current CLICK-only fine-tuned model never emits this yet;
    # the client also detects completion from switch state (see agent_controller).
    action: Literal["COMPLETE", "DONE"]


Action = Annotated[Union[ClickAction, CompleteAction], Field(discriminator="action")]
action_adapter: TypeAdapter[Action] = TypeAdapter(Action)


class ActResponse(BaseModel):
    action: Literal["CLICK", "COMPLETE", "DONE"]
    target_node_id: str | None = None
    latency_ms: float
    model: str


class HealthResponse(BaseModel):
    status: str
    model: str
    inference_ok: bool
