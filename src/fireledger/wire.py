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


class Layer(BaseModel):
    name: Literal["ffwi", "gust_ms", "wind_ms", "rh", "temp_c", "wind_from_deg"]
    unit: str
    label: str
    meaning: str
    values: list[list[float | None]] = Field(description="values[hour][point]. null: missing, never zero")


class RiskGrid(BaseModel):
    """Forecast weather for every 1 km square and hour. Not a prediction that a fire will start."""
    source: str
    times: list[Time]
    issued: list[Time | None] = Field(description="When the forecast for each hour was made")
    corners: list[float] = Field(description="longitude, latitude, longitude, latitude, ...")
    cell_ids: list[int]
    cell_corners: list[int] = Field(description="Four places in the list of corners for each square, in order around it")
    cell_points: list[int] = Field(description="Which 3 km forecast point each square uses")
    layers: list[Layer]


class Outline(BaseModel):
    kind: Literal["reached", "half"] = Field(description="reached: nearly all runs (9 in 10) burned it during this hour and not "
                                             "before. half: at least half of the runs burned it by this hour")
    hour: int = Field(description="Hours after the start, from 1")
    geometry: Geometry


class SpreadRun(BaseModel):
    fire_id: UUID = Field(description="The same id as in /v1/changes, where the mapped outline is")
    name: str
    start: Time
    lon: float
    lat: float
    hours: int
    runs: int
    issued: list[Time]
    nearly_all_ha: list[float] = Field(description="Total area by the end of each hour")
    half_ha: list[float]
    warnings: list[str]
    outlines: list[Outline]


class NotSimulated(BaseModel):
    fire_id: UUID
    name: str
    reason: str


class SpreadRuns(BaseModel):
    source: str
    runs: list[SpreadRun]
    not_simulated: list[NotSimulated] = Field(description="Fires that were tried and refused, with the reason")


class Ranking(BaseModel):
    """How well one score sorts squares. Ranking: the chance that a burning square scores above another one that day; 0.5 is a coin toss."""
    label: str
    trained: bool = Field(description="false: a simple score nobody trained")
    top_share: float = Field(description="Part of the burning squares inside the riskiest 5% of all squares and days")
    small_days: float
    big_days: float


class SpreadCheck(BaseModel):
    name: str
    hours: float
    model_overlap: float = Field(description="Shared area divided by combined area, on newly burned ground")
    ring_overlap: float = Field(description="The same for a plain ring of equal area")
    seen_ha: float = Field(description="Newly burned ground seen by satellites")
    model_ha: float = Field(description="New ground burned by at least half of the runs")
    town_share: float | None = Field(description="Part of the missed ground that is mapped as town. null: nothing was missed")


class SaidAndBurned(BaseModel):
    said: float = Field(description="Average part of the runs that burned this ground")
    burned: float = Field(description="Part of this ground where satellites saw fire")


class WindCheck(BaseModel):
    label: str
    hours: int
    measured_ms: float
    forecast_ms: float


class TestDay(BaseModel):
    day: date
    classes: list[int | None] = Field(description="One per cell: 0 under 0.1%, 1 to 0.5%, 2 to 2%, 3 to 5%, 4 above. null: no prediction")
    burned: list[int] = Field(description="Places in the list of cells where fire was newly seen that day")


class Checks(BaseModel):
    """How good the forecasts were, measured on past fires. Nothing here is live."""
    source: str
    days: int
    burning: int = Field(description="Newly burning squares, counted once per day")
    two_day_share: float = Field(description="Part of them on the two biggest days")
    big_day_squares: int
    small_days: int
    big_days: int
    rankings: list[Ranking]
    spread: list[SpreadCheck]
    reliability: list[SaidAndBurned]
    wind: list[WindCheck]
    detections: int
    detections_without_snpp: int = Field(description="Left when the satellite that stopped in November 2026 is taken out")
    cell_ids: list[int]
    town_edge: list[int | None] = Field(description="One per cell: 0 wild land, 1 town meets wild land, 2 town, 3 little that burns")
    test_days: list[TestDay]


class Warning(BaseModel):
    """An official message from the National Weather Service, in its own words."""
    id: str
    event: str
    headline: str
    area: str
    severity: str
    starts_at: Time
    ends_at: Time
    advice: str | None
    geometry: Geometry | None = Field(description="null: the shape is unknown, so nobody may be told they are outside it")


class LiveFire(BaseModel):
    id: UUID
    name: str
    acres: float | None = Field(description="null when nobody reported a size")
    contained_percent: float | None
    started_at: Time | None
    updated_at: Time | None
    confirmed: bool = Field(description="It has a name, a size or an outline. false: only a dispatch call, which may be nothing")
    geometry: Geometry
    outline: Geometry | None


class Now(BaseModel):
    """Copied from official feeds. Each part says when it was last checked; an old time means a feed or this server is failing."""
    warnings_checked_at: Time | None
    warnings: list[Warning]
    fires_checked_at: Time | None
    fires: list[LiveFire]


class Problem(BaseModel):
    detail: str
