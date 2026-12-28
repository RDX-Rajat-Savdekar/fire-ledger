"""The exact shape of every request and answer. FastAPI turns this into /openapi.json, which a typed client is built from."""
from datetime import date, datetime, timezone
from typing import Annotated, Any, Literal
from uuid import UUID

from pydantic import AwareDatetime, BaseModel, Field, PlainSerializer, TypeAdapter

from fireledger.sync import Create, Delete, Edit


def _utc(t: datetime) -> str:
    return t.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


# Whole seconds and a Z: some standard ISO 8601 decoders refuse fractions. Order never depends on it; the cursor does that.
Time = Annotated[AwareDatetime, PlainSerializer(_utc, return_type=str),
                 Field(json_schema_extra={"format": "date-time"}, examples=["2025-01-07T18:30:00Z"])]


class Geometry(BaseModel):
    """GeoJSON geometry, longitude before latitude, WGS 84. How deep the coordinates nest depends on the type."""
    type: Literal["Point", "MultiPoint", "LineString", "MultiLineString", "Polygon", "MultiPolygon"]
    coordinates: list[Any]


class Damage(BaseModel):
    checked: bool = Field(description="false: no inspection record. That is unknown, not zero damage.")
    buildings: dict[str, int] | None = Field(None, description="Inspected buildings per damage class")


class Satellite(BaseModel):
    checked: bool = Field(description="false: no satellite file covers this fire. That is unknown, not zero detections.")
    detections: int | None = None
    first_seen: Time | None = None


class FireFields(BaseModel):
    id: UUID
    name: str
    started_on: date | None = Field(description="Los Angeles calendar day")
    started_at: Time | None = Field(description="null when the sources give only a day")
    acres: float | None = Field(description="null when nobody reported a size")
    county: str | None
    damage: Damage
    satellite: Satellite
    needs_review: bool = Field(description="true: another record might be the same fire and a person has not decided")
    reported_location: Geometry | None = Field(
        None, description="A point the agencies gave, often the nearest road junction. Not a precise origin.")
    changed_at: Time


class Fire(FireFields):
    geometry: Geometry


class FlightOutline(BaseModel):
    seen_at: Time = Field(description="When the aircraft mapped it")
    acres: float | None
    source: str
    geometry: Geometry


class FlightOutlines(BaseModel):
    fire_id: UUID
    outlines: list[FlightOutline] = Field(description="Oldest first. Empty means no flight is known, not that the fire did not grow.")


class Report(BaseModel):
    id: UUID
    version: int = Field(description="Send this as base_version when editing or deleting")
    note: str
    status: Literal["open", "closed"]
    device_id: str = Field(description="A claim: there is no sign-in")
    device_time: Time = Field(description="A claim: phone clocks can be wrong")
    changed_at: Time
    geometry: Geometry


class Removed(BaseModel):
    kind: Literal["fire", "report"]
    id: UUID


class Changes(BaseModel):
    fires: list[Fire]
    reports: list[Report]
    removed: list[Removed] = Field(description="Deleted, or no longer in this area")
    cursor: str = Field(description="Store it in the same transaction as the rows, and send it next time")
    more: bool = Field(description="true: ask again at once with the new cursor")
    server_time: Time


class LooseOp:
    """Accept any object, but describe the real choices in the schema. One bad action must not block the others."""
    @classmethod
    def __get_pydantic_json_schema__(cls, _, handler):
        return handler(TypeAdapter(Annotated[Create | Edit | Delete, Field(discriminator="type")]).core_schema)


class Push(BaseModel):
    device_id: str = Field(min_length=1, max_length=64, pattern=r"^[\w-]+$")
    ops: list[Annotated[dict, LooseOp]] = Field(min_length=1, max_length=100)


class ServerReport(BaseModel):
    version: int
    note: str
    status: Literal["open", "closed"]
    deleted: bool
    device_id: str


class OpResult(BaseModel):
    op_id: str | None = Field(description="null only if the action had no readable op_id")
    report_id: UUID | None = None
    result: Literal["applied", "conflict", "retry", "rejected"]
    version: int | None = Field(None, description="The report's new version, when applied")
    current: ServerReport | None = Field(None, description="What the server had, when in conflict")
    reason: str | None = Field(None, description="Why, for retry and rejected")


class PushResult(BaseModel):
    results: list[OpResult] = Field(description="One per action, in the order sent")


class Fact(BaseModel):
    field: Literal["name", "started_at", "acres", "county", "reported_location", "geom"]
    value: str
    chosen: bool
    reason: str
    source: str
    method: str | None
    reported_at: Time | None
    fetched_at: Time
    url: str


class OpenQuestion(BaseModel):
    a_source: str
    a_key: str
    b_source: str
    b_key: str
    reason: str
    evidence: dict[str, Any]


class FireDetail(FireFields):
    deleted: bool
    facts: list[Fact] = Field(description="Every value any source gave, chosen or not")
    needs_a_person: list[OpenQuestion]


class Problem(BaseModel):
    detail: str
