FROM debian:bookworm-slim

# Version der Ente CLI, z. B. "v0.3.1" (ohne Praefix "ente-cli-").
# "latest" = neueste veroeffentlichte CLI-Version wird automatisch ermittelt.
ARG ENTE_CLI_VERSION=latest
ARG ENTE_REPO=ente/ente
ARG TARGETARCH

RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl jq tzdata \
 && rm -rf /var/lib/apt/lists/*

# Offizielles Release-Binary herunterladen und per SHA256SUMS pruefen
RUN set -eu; \
    arch="${TARGETARCH:-}"; \
    if [ -z "$arch" ]; then \
        case "$(uname -m)" in x86_64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) echo "Nicht unterstuetzte Architektur"; exit 1 ;; esac; \
    fi; \
    if [ "$ENTE_CLI_VERSION" = "latest" ]; then \
        tag=""; page=1; \
        while [ -z "$tag" ] && [ "$page" -le 10 ]; do \
            tag="$(curl -fsSL "https://api.github.com/repos/${ENTE_REPO}/releases?per_page=100&page=${page}" \
                   | jq -r '[.[] | select(.draft == false and .prerelease == false) | .tag_name | select(startswith("ente-cli-v"))][0] // empty')"; \
            page=$((page + 1)); \
        done; \
        [ -n "$tag" ] || { echo "Keine ente-cli Version gefunden"; exit 1; }; \
    else \
        tag="ente-cli-${ENTE_CLI_VERSION}"; \
    fi; \
    echo "Installiere ${tag} (${arch})"; \
    base="https://github.com/${ENTE_REPO}/releases/download/${tag}"; \
    asset="${tag}-linux-${arch}.tar.gz"; \
    cd /tmp; \
    curl -fsSLO "${base}/${asset}"; \
    curl -fsSLO "${base}/SHA256SUMS"; \
    sha256sum --check --ignore-missing SHA256SUMS; \
    tar -xzf "${asset}"; \
    install -m 0755 "$(find /tmp -type f -name ente | head -n1)" /usr/local/bin/ente; \
    rm -rf /tmp/*; \
    ente --version || true

COPY entrypoint.sh /entrypoint.sh
# Falls die Datei unter Windows mit CRLF gespeichert wurde
RUN sed -i 's/\r$//' /entrypoint.sh && chmod +x /entrypoint.sh

# CLI-Daten (Konten, Vault) liegen im Volume /cli-data – kein Schluesselbund im Container
ENV ENTE_CLI_HOME=/cli-data/home \
    HOME=/cli-data

VOLUME ["/cli-data", "/export"]

ENTRYPOINT ["/entrypoint.sh"]
CMD ["schedule"]
