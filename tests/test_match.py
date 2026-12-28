import pytest

from fireledger.match import Pair, compare_names, decide, human_decisions


def pair(**kw):
    base = dict(a_source="calfire", a_key="1", b_source="wfigs", b_key="2", a_name="Ridge Fire", b_name="RIDGE",
                a_acres=100.0, b_acres=101.0, same_incident=None, same_irwin=None, days=0, km=0.5)
    return Pair(**base | kw)


@pytest.mark.parametrize("a, b, expected", [
    ("Bouquet Fire", "BOQUET", "strong"), ("Gopher Fire", "MTZ/RRU/GOPHER", "strong"),
    ("Lilac Fire", "LILAC 2", "partial"), ("6-5 Fire", "6-2", "different"), ("Border 2 Fire", "BORDER 6", "partial"),
    ("Palisades", "Eaton", "different"), (None, "Eaton", "missing"), ("Fire", "Eaton", "missing")])
def test_names(a, b, expected):
    assert compare_names(a, b) == expected


@pytest.mark.parametrize("change, verdict", [
    ({}, "same"),
    ({"days": 1, "km": 4.9}, "same"),
    ({"km": 12}, "review"),                                             # same name, too far to be sure
    ({"days": 8}, "separate"),                                          # another Ridge Fire a week later
    ({"b_name": "RIDGE 2"}, "review"),                                  # numbers tell fires apart
    ({"b_name": "CANYON"}, "review"),                                   # other name, same place, day and size
    ({"b_name": "CANYON", "b_acres": 9000.0}, "separate"),
    ({"b_name": "CANYON", "b_acres": None}, "separate"),                # a missing size is not a matching size
    ({"days": None}, "separate"),                                       # a missing date never helps a match
    ({"same_irwin": True, "b_name": "CANYON"}, "same"),
    ({"same_irwin": True, "km": 259, "days": -34}, "review"),           # an official id can be wrong
    ({"same_incident": True, "b_name": "CANYON"}, "review")])
def test_verdicts(change, verdict):
    assert decide(pair(**change))[0] == verdict


def test_a_flight_may_come_weeks_after_the_start_but_not_before():
    assert decide(pair(b_source="air", days=30))[0] == "same"
    assert decide(pair(b_source="air", days=-5))[0] == "separate"


def test_hidden_ids_are_not_used():
    assert decide(pair(same_irwin=True, b_name="CANYON", b_acres=None), use_ids=False)[0] == "separate"


def test_a_decision_file_with_a_typo_is_refused(tmp_path):
    f = tmp_path / "d.csv"
    f.write_text("a_source,a_key,b_source,b_key,verdict,decided_by,decided_on,why\ncalfire,1,wfigs,2,smae,me,2026-01-01,x\n")
    with pytest.raises(ValueError):
        human_decisions(f)
