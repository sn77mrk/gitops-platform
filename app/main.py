"""Tiny HTTP service that is deployed by the GitOps pipeline in this repository."""
import os

from fastapi import FastAPI, Response
from prometheus_client import CONTENT_TYPE_LATEST, Counter, generate_latest
from pydantic import BaseModel

app = FastAPI(title="orders-api", version=os.getenv("APP_VERSION", "dev"))
ORDERS_READ = Counter("orders_read_total", "Orders returned by the API")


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
    ORDERS_READ.inc()
    return {"order_id": order_id, "status": "created"}


@app.get("/metrics", include_in_schema=False)
def metrics() -> Response:
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)
