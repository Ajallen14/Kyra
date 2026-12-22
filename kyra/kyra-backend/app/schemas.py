from typing import Annotated, Any, Literal, Optional, Union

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
            recent = self.history[-5:]
            lines: list[str] = []
            for i, h in enumerate(recent, 1):
                a = str(h.get("action", "")).upper()
                if a in ("CLICK", "LONG_PRESS"):
                    tid = h.get("target_node_id", "")
                    lines.append(f'{i}. {a} id="{tid}"')
                elif a == "TYPE":
                    txt = str(h.get("text", ""))[:60]
                    lines.append(f'{i}. TYPE text="{txt}"')
                elif a == "SCROLL":
                    dirn = h.get("direction", "down")
                    lines.append(f'{i}. SCROLL direction="{dirn}"')
                elif a == "OPEN_APP":
                    an = h.get("app_name", "")
                    lines.append(f'{i}. OPEN_APP app_name="{an}"')
                else:
                    lines.append(f"{i}. {a}")
            if lines:
                joined = "\n".join(lines)
                prompt += f"\nHistory:\n{joined}"
        return prompt


class ClickAction(BaseModel):
    action: Literal["CLICK"]
    target_node_id: str

    @field_validator("target_node_id", mode="before")
    @classmethod
    def _coerce_id(cls, v: Any) -> Any:
        return str(v) if isinstance(v, int) else v


class LongPressAction(BaseModel):
    action: Literal["LONG_PRESS"]
    target_node_id: str

    @field_validator("target_node_id", mode="before")
    @classmethod
    def _coerce_id(cls, v: Any) -> Any:
        return str(v) if isinstance(v, int) else v


class TypeAction(BaseModel):
    # Text input into an editable node. target_node_id optional: when absent,
    # the client types into the currently focused input.
    action: Literal["TYPE"]
    text: str
    target_node_id: str | None = None
    submit: bool = False

    @field_validator("target_node_id", mode="before")
    @classmethod
    def _coerce_id(cls, v: Any) -> Any:
        return str(v) if isinstance(v, int) else v


class ScrollAction(BaseModel):
    action: Literal["SCROLL"]
    direction: Literal["up", "down", "left", "right"]


class OpenAppAction(BaseModel):
    action: Literal["OPEN_APP"]
    app_name: str


class BackAction(BaseModel):
    action: Literal["BACK"]


class HomeAction(BaseModel):
    action: Literal["HOME"]


class WaitAction(BaseModel):
    action: Literal["WAIT"]


class CompleteAction(BaseModel):
    # Terminal action: goal achieved, nothing to execute. DONE is an alias.
    action: Literal["COMPLETE", "DONE"]


Action = Annotated[
    Union[
        ClickAction,
        LongPressAction,
        TypeAction,
        ScrollAction,
        OpenAppAction,
        BackAction,
        HomeAction,
        WaitAction,
        CompleteAction,
    ],
    Field(discriminator="action"),
]
action_adapter: TypeAdapter[Action] = TypeAdapter(Action)


class ActResponse(BaseModel):
    action: Literal[
        "CLICK", "LONG_PRESS", "TYPE", "SCROLL", "OPEN_APP", "BACK", "HOME",
        "WAIT", "COMPLETE", "DONE",
    ]
    target_node_id: str | None = None
    text: str | None = None
    submit: bool = False
    direction: str | None = None
    app_name: str | None = None
    latency_ms: float
    model: str


class PlanRequest(BaseModel):
    prompt: str


class PlanResponse(BaseModel):
    intent_type: Literal["open_app", "media_play", "media_search", "web_search", "ui_task"]
    target_app: str | None = None
    query: str | None = None
    sub_goal: str | None = None
    latency_ms: float = 0.0


class HealthResponse(BaseModel):
    status: str
    model: str
    inference_ok: bool
