from datetime import date

import pytest
from conftest import calfire, frap, air

from fireledger import adapters


@pytest.mark.parametrize("raw", ["CALAC 009087", "2025-CALAC-009087", "CALAC00009087", "calac 9087"])
def test_one_incident_number_written_four_ways(raw):
    assert adapters.incident_id(2025, raw) == "2025-CALAC-9087"


@pytest.mark.parametrize("raw", ["2025-CALUR-CA-FWR", "", None, "91c7775a-98f7-45b3-a8c1-3433796360ca"])
def test_an_odd_incident_number_is_not_guessed(raw):
    assert adapters.incident_id(2025, raw) is None


def test_an_evening_start_belongs_to_the_local_day():
    row = adapters.calfire(calfire(started="2025-01-08T02:18:00Z"))
    assert row.started_on == date(2025, 1, 7)


def test_a_calendar_day_is_not_shifted_by_time_zone():
    assert adapters.frap(frap(day="2025-01-08")).started_on == date(2025, 1, 8)


def test_zero_acres_means_not_reported():
    assert adapters.calfire(calfire(acres=0.0)).acres is None


def test_flood_and_swapped_coordinates_are_set_aside_with_a_reason():
    assert adapters.calfire(calfire(Type="Flood")).problem == "not a wildfire: Flood"
    assert adapters.calfire(calfire(lon=34.1, lat=-118.5)).problem == "position outside California"


def test_fire_name_is_read_from_the_flight_name():
    row = adapters.air(air("a", "2025-01-08T06:00:00+00:00", 90.0, "CA-ANF-BOQUET-N50X"))
    assert (row.name, row.started_on) == ("BOQUET", None)


def test_satellite_time_with_lost_zeros():
    r = {"satellite": "N", "acq_date": "2025-01-07", "acq_time": "42", "latitude": "34.1", "longitude": "-118.5"}
    assert adapters.viirs(r).reported_at.isoformat() == "2025-01-07T00:42:00+00:00"
