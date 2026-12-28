# The usual postgis/postgis image has no arm64 build. Official Postgres plus the PostGIS package runs on both.
FROM postgres:17
RUN apt-get update && apt-get install -y --no-install-recommends postgresql-17-postgis-3 && rm -rf /var/lib/apt/lists/*
