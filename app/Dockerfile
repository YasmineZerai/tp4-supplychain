# syntax=docker/dockerfile:1
# catalog-api - image DURCIE (TP4)
# - images de base Chainguard (Wolfi) : tres peu de paquets, correctifs quotidiens ;
# - les deux images de base sont EPINGLEES PAR DIGEST (sha256) : un tag est mutable, un digest non.
#   scripts/etape-2-iac.ps1 resout le digest du jour et le fixe ci-dessous.

# --- Etape 1 : construction (pip et le shell restent ici, pas dans l'image finale)
FROM chainguard/python:latest-dev@sha256:a940d25c3807f523fc5b9bd6e9af0b95f04483d60c7434cd365cdb6fece39cd5 AS builder
USER root
ENV PIP_NO_CACHE_DIR=1 PIP_DISABLE_PIP_VERSION_CHECK=1 PYTHONDONTWRITEBYTECODE=1
WORKDIR /build
COPY requirements.txt .
RUN pip install --no-compile --prefer-binary --target /deps -r requirements.txt \
 && python -m compileall -q /deps

# --- Etape 2 : execution (sans shell, sans gestionnaire de paquets, sans pip)
FROM chainguard/python:latest@sha256:f166d50e3c50e03e7648641203735fabb68d9f762e6739a15d4e2bde4ae2f24f
LABEL org.opencontainers.image.title="catalog-api" \
      org.opencontainers.image.source="https://github.com/YasmineZerai/tp4-supplychain" \
      org.opencontainers.image.description="catalog-api - TP4 DevSecOps Supply Chain"
ENV PYTHONPATH=/app/deps PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
WORKDIR /app
# Fichiers appartenant a root : l'utilisateur de l'application ne peut pas les modifier.
COPY --from=builder --chown=0:0 /deps /app/deps
COPY --chown=0:0 app.py /app/app.py
# Utilisateur non-root explicite (UID/GID numeriques, verifiables par Kubernetes).
USER 65532:65532
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --retries=3 \
  CMD ["/usr/bin/python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/health', timeout=2)"]
ENTRYPOINT ["/usr/bin/python", "/app/app.py"]
