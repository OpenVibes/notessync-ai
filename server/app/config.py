from functools import lru_cache
from pydantic import Field
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        extra="ignore",
    )

    database_url: str = Field(..., min_length=1)
    jwt_secret: str = Field(..., min_length=16)
    allow_registration: bool = False
    access_token_ttl: int = Field(default=3600, ge=1)
    refresh_token_ttl_days: int = Field(default=90, ge=1)
    ollama_url: str = "http://127.0.0.1:11434"
    embed_model: str = "bge-m3"
    embed_dim: int = Field(default=1024, ge=1)
    llm_model: str = "qwen2.5:7b"
    llm_num_ctx: int = Field(default=16384, ge=1024)
    index_debounce_seconds: float = Field(default=2.0, ge=0.0)
    index_poll_interval_seconds: float = Field(default=0.5, ge=0.02)
    ollama_embed_timeout_seconds: float = Field(default=30.0, ge=1.0)
    ollama_llm_timeout_seconds: float = Field(default=120.0, ge=1.0)
    embed_cache_size: int = Field(default=512, ge=16)
    port: int = 8800
    log_level: str = "INFO"
    app_version: str = "0.1.0"
    max_request_body_bytes: int = 110 * 1024 * 1024


@lru_cache(maxsize=1)
def get_settings() -> Settings:
    return Settings()
