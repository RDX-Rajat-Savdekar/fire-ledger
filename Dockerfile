# Code only. No downloaded data and no secrets end up in the image.
FROM python:3.13-slim AS build
COPY --from=ghcr.io/astral-sh/uv:0.9 /uv /bin/uv
WORKDIR /app
ENV UV_COMPILE_BYTECODE=1 UV_LINK_MODE=copy
COPY pyproject.toml uv.lock README.md ./
RUN uv sync --locked --no-dev --no-install-project
COPY src src
RUN uv sync --locked --no-dev --no-editable

FROM python:3.13-slim
RUN useradd --create-home app
COPY --from=build /app/.venv /app/.venv
USER app
EXPOSE 8010
HEALTHCHECK --interval=5s --start-period=20s CMD ["/app/.venv/bin/python", "-c", "import urllib.request as u; u.urlopen('http://localhost:8010/health')"]
CMD ["/app/.venv/bin/uvicorn", "--factory", "fireledger.api:create_app", "--host", "0.0.0.0", "--port", "8010"]
