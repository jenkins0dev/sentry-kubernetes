FROM debian:bookworm-slim

ARG SENTRY_SELF_HOSTED_VERSION=26.11.0

ENV DEBIAN_FRONTEND=noninteractive
ENV SENTRY_SELF_HOSTED_VERSION=${SENTRY_SELF_HOSTED_VERSION}

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash \
        ca-certificates \
        curl \
        git \
        gnupg \
        haproxy \
        iptables \
        openssl \
    && install -m 0755 -d /etc/apt/keyrings \
    && curl -fsSL https://download.docker.com/linux/debian/gpg \
        | gpg --dearmor -o /etc/apt/keyrings/docker.gpg \
    && chmod a+r /etc/apt/keyrings/docker.gpg \
    && . /etc/os-release \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/debian ${VERSION_CODENAME} stable" \
        > /etc/apt/sources.list.d/docker.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
        containerd.io \
        docker-ce \
        docker-ce-cli \
        docker-compose-plugin \
    && compose_version="$(docker compose version --short)" \
    && dpkg --compare-versions "$compose_version" ge 2.32.2 \
    && apt-get purge -y --auto-remove gnupg \
    && rm -rf /var/lib/apt/lists/*

RUN git clone --depth 1 --branch "${SENTRY_SELF_HOSTED_VERSION}" \
    https://github.com/getsentry/self-hosted.git /opt/sentry-self-hosted

COPY docker/entrypoint.sh /usr/local/bin/sentry-kubernetes-entrypoint
COPY docker/haproxy.cfg /etc/haproxy/haproxy.cfg

RUN chmod 0755 /usr/local/bin/sentry-kubernetes-entrypoint \
    && haproxy -c -f /etc/haproxy/haproxy.cfg

EXPOSE 8080

ENTRYPOINT ["/usr/local/bin/sentry-kubernetes-entrypoint"]
