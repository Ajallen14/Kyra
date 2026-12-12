import os
from dataclasses import dataclass

from dotenv import load_dotenv

load_dotenv()


@dataclass(frozen=True)
class Settings:
    inference_base_url: str = os.getenv("INFERENCE_BASE_URL", "http://localhost:11434").rstrip("/")
    model_name: str = os.getenv("MODEL_NAME", "kyra-qwen35")
    host: str = os.getenv("HOST", "0.0.0.0")
    port: int = int(os.getenv("PORT", "8000"))
    inference_timeout_seconds: float = float(os.getenv("INFERENCE_TIMEOUT_SECONDS", "120"))


settings = Settings()
