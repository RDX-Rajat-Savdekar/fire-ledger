"""The phone app's tests decode the files in Fixtures. Here the server checks that it would really send them."""
import json
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from fireledger import wire
from fireledger.api import create_app

FIXTURES = Path(__file__).parents[1] / "ios/Core/Tests/EmberlogCoreTests/Fixtures"
MODELS = {"changes": wire.Changes, "fire": wire.FireDetail, "risk": wire.RiskGrid, "spread": wire.SpreadRuns, "checks": wire.Checks, "now": wire.Now, "outlines": wire.FlightOutlines}


@pytest.mark.parametrize("name", MODELS)
def test_the_app_is_tested_with_answers_the_server_could_give(name):
    body = json.loads((FIXTURES / f"{name}.json").read_text())
    # A renamed or removed field disappears on the way through the model, and the two no longer match.
    assert MODELS[name].model_validate(body).model_dump(mode="json", exclude_unset=True) == body


def test_the_server_accepts_what_the_app_sends(conn, database):
    with TestClient(create_app(database)) as api:
        r = api.post("/v1/ops", content=(FIXTURES / "push.json").read_text(), headers={"Content-Type": "application/json"})
    assert [a["result"] for a in r.json()["results"]] == ["applied"] * 3
