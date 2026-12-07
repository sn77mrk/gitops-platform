"""Tiny HTTP service that is deployed by the GitOps pipeline in this repository."""
import os

from fastapi import FastAPI
from pydantic import BaseModel

app = FastAPI(title="orders-api", version=os.getenv("APP_VERSION", "dev"))


class Health(BaseModel):
    status: str
    version: str
    environment: str


@app.get("/healthz", response_model=Health)
def healthz() -> Health:
    """Liveness and readiness probe target."""
    return Health(
        status="ok",
        version=app.version,
        environment=os.getenv("APP_ENV", "local"),
    )


@app.get("/orders/{order_id}")
def get_order(order_id: int) -> dict:
    return {"order_id": order_id, "status": "created"}
