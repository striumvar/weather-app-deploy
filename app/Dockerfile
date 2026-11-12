# Base image by digest. requirements.lock pins every dependency with hashes; regenerate it
# when requirements.txt changes (command in the lock file's header).
FROM python:3.12-slim@sha256:aa943ce411423c7582288f18707ff66eddcbaeb510502d747a72aeb34f30d159 AS builder

WORKDIR /app

COPY requirements.lock .

RUN pip install --no-cache-dir --require-hashes --prefix=/install -r requirements.lock


FROM python:3.12-slim@sha256:aa943ce411423c7582288f18707ff66eddcbaeb510502d747a72aeb34f30d159

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

WORKDIR /app

COPY --from=builder /install /usr/local

RUN groupadd --gid 10001 app \
    && useradd --uid 10001 --gid app --no-create-home --shell /usr/sbin/nologin app

COPY --chown=10001:10001 app.py app_event_logging.py app_metrics.py weather_errors.py weather_service.py ./
COPY --chown=10001:10001 templates/ ./templates/

EXPOSE 5000

USER 10001:10001

# --no-control-socket: gunicorn 26's admin socket would go to $HOME, which the read-only root does not
# allow; nothing uses it.
CMD ["gunicorn", "-b", "0.0.0.0:5000", "--workers", "1", "--worker-tmp-dir", "/tmp", "--keep-alive", "75", "--no-control-socket", "app:app"]
