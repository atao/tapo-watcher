# tapo-watcher container image.
# Needs the host network (`--network host`): phones are detected through the
# host's ARP table and pings on the LAN, which a bridged container cannot see.
FROM python:3.13-slim

# ping + ip (iproute2) are used for phone detection; ping gets cap_net_raw so
# it works for the non-root user
RUN apt-get update \
    && apt-get install -y --no-install-recommends iputils-ping iproute2 libcap2-bin \
    && setcap cap_net_raw+ep /usr/bin/ping \
    && rm -rf /var/lib/apt/lists/*

COPY --from=ghcr.io/astral-sh/uv:0.11 /uv /usr/local/bin/uv

ENV UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PROJECT_ENVIRONMENT=/opt/venv \
    PYTHONUNBUFFERED=1

WORKDIR /app
COPY pyproject.toml uv.lock ./
RUN uv sync --frozen --no-dev --no-install-project
COPY tapo_watcher.py ./

RUN useradd --uid 1000 --no-create-home --home-dir /data tapo \
    && mkdir -p /data && chown tapo /data

# Config: environment variables and/or /data/tapo.env (environment wins).
# /data also holds the learned away delays; mount it as a volume.
ENV PATH=/opt/venv/bin:$PATH \
    TAPO_ENV_FILE=/data/tapo.env \
    STATE_FILE=/data/tapo-watcher.state.json

USER tapo
VOLUME ["/data"]
# As PID 1, Python ignores SIGTERM (docker stop would wait 10 s, then
# SIGKILL); SIGINT raises KeyboardInterrupt, which exits cleanly.
STOPSIGNAL SIGINT
ENTRYPOINT ["python", "/app/tapo_watcher.py"]
