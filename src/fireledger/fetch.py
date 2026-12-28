"""Download each official source once and keep the bytes exactly as received.

One download is a snapshot folder: data/raw/<dataset>/<UTC time>/page-* plus manifest.json.
The manifest is written last, so a folder without one is an interrupted download and is ignored.
"""
import hashlib
import json
import shutil
import sys
from datetime import datetime, timezone
from pathlib import Path

import requests

RAW = Path(__file__).resolve().parents[2] / "data" / "raw"
PAGE = 1000

_CALFIRE_GIS = "https://services1.arcgis.com/jUJYIo9tSA7EHvfZ/arcgis/rest/services"
_NIFC_GIS = "https://services3.arcgis.com/T4QMspbfLg3qTGWY/arcgis/rest/services"
CALFIRE_URL = "https://incidents.fire.ca.gov/umbraco/api/IncidentApi/List"


def _wfigs(year: int) -> dict:
    return {
        "url": f"{_NIFC_GIS}/WFIGS_Interagency_Perimeters/FeatureServer/0/query",
        "where": f"attr_POOState='US-CA' AND attr_FireDiscoveryDateTime >= DATE '{year}-01-01'"
                 f" AND attr_FireDiscoveryDateTime < DATE '{year + 1}-01-01'",
        "fields": "OBJECTID,GlobalID,poly_SourceGlobalID,poly_IncidentName,poly_GISAcres,poly_DateCurrent,"
                  "poly_PolygonDateTime,poly_MapMethod,poly_FeatureCategory,poly_IRWINID,attr_IrwinID,"
                  "attr_IncidentName,attr_FireDiscoveryDateTime,attr_ContainmentDateTime,attr_IncidentSize,"
                  "attr_InitialLatitude,attr_InitialLongitude,attr_UniqueFireIdentifier,attr_POOCounty,"
                  "attr_IncidentTypeCategory,attr_CpxName,attr_ModifiedOnDateTime_dt",
    }


# Dataset name = source, dash, season. Fields are listed by name. For DINS this is the privacy rule:
# street address, parcel number, assessed value and year built are never requested, so they are never here.
DATASETS = {
    "calfire-2025": {"url": CALFIRE_URL, "year": 2025},
    "calfire-2026": {"url": CALFIRE_URL, "year": 2026},
    "wfigs-2025": _wfigs(2025),
    "wfigs-2026": _wfigs(2026),
    "frap-2025": {  # the 2026 season is not published yet
        "url": f"{_CALFIRE_GIS}/2025_California_Fire_Perimeters_View/FeatureServer/0/query",
        "where": "YEAR_=2025",
        "fields": "OBJECTID,GlobalID,YEAR_,AGENCY,UNIT_ID,FIRE_NAME,INC_NUM,IRWINID,ALARM_DATE,CONT_DATE,"
                  "GIS_ACRES,COMPLEX_NAME,COMMENTS",
    },
    "air-2026": {  # perimeters mapped from aircraft; the public layer holds the current season only
        "url": f"{_CALFIRE_GIS}/CA_Perimeters_NIFC_FIRIS_public_view/FeatureServer/0/query",
        "where": "1=1",
        "fields": "OBJECTID,GlobalID,type,source,poly_DateCurrent,mission,incident_name,incident_number,"
                  "area_acres,description,FireDiscoveryDate,CreationDate,EditDate",
    },
    "dins-2025": {  # 2025 and later
        "url": f"{_CALFIRE_GIS}/POSTFIRE_MASTER_DATA_SHARE/FeatureServer/0/query",
        "where": "INCIDENTSTARTDATE >= DATE '2025-01-01'",
        "fields": "OBJECTID,GLOBALID,DAMAGE,STRUCTURETYPE,STRUCTURECATEGORY,INCIDENTNAME,INCIDENTNUM,"
                  "INCIDENTSTARTDATE,COUNTY",
    },
}


def _get(url: str, params: dict) -> bytes:
    r = requests.get(url, params=params, timeout=120)
    r.raise_for_status()
    body = json.loads(r.content)
    if isinstance(body, dict) and "error" in body:  # ArcGIS reports errors with HTTP 200
        raise RuntimeError(f"{url}: {body['error']}")
    return r.content


def download(dataset: str) -> tuple[list[bytes], dict]:
    s = DATASETS[dataset]
    if "year" in s:
        params = {"year": s["year"], "inactive": "true"}
        page = _get(CALFIRE_URL, params)
        n = len(json.loads(page))
        return [page], {"url": CALFIRE_URL, "params": params, "expected": n, "received": n}
    expected = json.loads(_get(s["url"], {"where": s["where"], "returnCountOnly": "true", "f": "json"}))["count"]
    params = {"where": s["where"], "outFields": s["fields"], "orderByFields": "OBJECTID",
              "resultRecordCount": PAGE, "f": "geojson"}
    pages, ids = [], set()
    while len(ids) < expected:
        page = _get(s["url"], params | {"resultOffset": len(ids)})
        new = {f["properties"]["OBJECTID"] for f in json.loads(page)["features"]}
        if not new - ids:
            break
        ids |= new
        pages.append(page)
    if len(ids) != expected:
        raise RuntimeError(f"{dataset}: expected {expected} rows, received {len(ids)}")
    return pages, {"url": s["url"], "params": params, "expected": expected, "received": len(ids)}


def snapshots(dataset: str, root: Path = RAW) -> list[Path]:
    """Complete snapshots, oldest first."""
    return sorted(m.parent for m in (root / dataset).glob("*/manifest.json"))


def save(dataset: str, pages: list[bytes], about: dict, root: Path = RAW, now: datetime | None = None) -> Path | None:
    """Write a snapshot, or return None when the newest one already holds exactly these bytes."""
    hashes = [hashlib.sha256(p).hexdigest() for p in pages]
    old = snapshots(dataset, root)
    if old and [f["sha256"] for f in json.loads((old[-1] / "manifest.json").read_text())["files"]] == hashes:
        return None
    now = now or datetime.now(timezone.utc)
    folder = root / dataset / now.strftime("%Y%m%dT%H%M%S%fZ")
    folder.mkdir(parents=True)
    try:
        files = []
        for i, (page, digest) in enumerate(zip(pages, hashes)):
            name = f"page-{i:03}.{'csv' if dataset.startswith('viirs') else 'json'}"
            (folder / name).write_bytes(page)
            files.append({"name": name, "sha256": digest, "bytes": len(page)})
        manifest = {"dataset": dataset, "fetched_at": now.isoformat(), **about, "files": files}
        tmp = folder / "manifest.tmp"
        tmp.write_text(json.dumps(manifest, indent=2))
        tmp.replace(folder / "manifest.json")
    except BaseException:
        shutil.rmtree(folder, ignore_errors=True)
        raise
    return folder


def import_viirs(folder: Path, root: Path = RAW) -> Path | None:
    """Copy VIIRS files another project already downloaded, with each file's own source and time."""
    paths = sorted(folder.glob("VIIRS_*.csv"))
    pages, origin = [], []
    for p in paths:
        meta = json.loads(p.with_name(p.name + ".meta.json").read_text())
        body = p.read_bytes()
        if hashlib.sha256(body).hexdigest() != meta["sha256"]:
            raise RuntimeError(f"{p.name}: bytes do not match the recorded checksum")
        pages.append(body)
        origin.append({"name": p.name, "url": meta["url"], "fetched_at": meta["fetched_at_utc"]})
    # The box the files were requested for: outside it, or outside January 2025, "no detection" is unknown, not zero.
    about = {"url": origin[0]["url"], "params": {"bbox": [-118.95, 32.75, -117.64, 34.85],
             "first_day": "2025-01-01", "last_day": "2025-02-01"}, "origin": origin}
    return save("viirs-2025", pages, about, root)


def main(names: list[str]) -> None:
    if names[:1] == ["import-viirs"]:
        print(import_viirs(Path(names[1])) or "unchanged, nothing written")
        return
    for dataset in names or DATASETS:
        pages, about = download(dataset)
        folder = save(dataset, pages, about)
        size = sum(map(len, pages)) / 1e6
        print(f"{dataset}: {about['received']} rows, {size:.1f} MB, {folder or 'unchanged, nothing written'}")


if __name__ == "__main__":
    main(sys.argv[1:])
