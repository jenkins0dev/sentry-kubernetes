#!/usr/bin/env bash
set -Eeuo pipefail

DATA_DIR=/data
SENTRY_DIR="${DATA_DIR}/self-hosted"
DOCKERD_PID=
MANAGED_PID=
COMPOSE_STARTED=0

run_managed() {
    local status=0
    "$@" &
    MANAGED_PID=$!
    wait "${MANAGED_PID}" || status=$?
    MANAGED_PID=
    return "${status}"
}

shutdown() {
    local status=$?
    trap - EXIT TERM INT

    if [[ -n "${MANAGED_PID}" ]] && kill -0 "${MANAGED_PID}" 2>/dev/null; then
        kill -TERM "${MANAGED_PID}" || echo "Failed to signal child process ${MANAGED_PID}." >&2
        wait "${MANAGED_PID}" || true
    fi

    if [[ "${COMPOSE_STARTED}" -eq 1 ]] && docker info >/dev/null 2>&1; then
        if ! docker compose stop --timeout "${SENTRY_STOP_TIMEOUT:-120}"; then
            echo "Failed to cleanly stop the Sentry Compose services." >&2
        fi
    fi

    if [[ -n "${DOCKERD_PID}" ]] && kill -0 "${DOCKERD_PID}" 2>/dev/null; then
        kill -TERM "${DOCKERD_PID}" || echo "Failed to signal the Docker daemon." >&2
        wait "${DOCKERD_PID}" || status=$?
    fi

    exit "${status}"
}

trap shutdown EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

mkdir -p "${DATA_DIR}"
if [[ ! -f "${DATA_DIR}/source-initialized" ]]; then
    mkdir -p "${SENTRY_DIR}"
    cp -a /opt/sentry-self-hosted/. "${SENTRY_DIR}/"
    secret="$(openssl rand -hex 32)"
    sed -i "s/^LAUNCHPAD_RPC_SHARED_SECRET=supersecret$/LAUNCHPAD_RPC_SHARED_SECRET=${secret}/" \
        "${SENTRY_DIR}/.env"
    printf '%s\n' "${SENTRY_SELF_HOSTED_VERSION}" > "${DATA_DIR}/source-version"
    touch "${DATA_DIR}/source-initialized"
elif [[ "$(cat "${DATA_DIR}/source-version")" != "${SENTRY_SELF_HOSTED_VERSION}" ]]; then
    git -C "${SENTRY_DIR}" stash push --include-untracked \
        -m "Preserve local Sentry configuration during release upgrade"
    git -C "${SENTRY_DIR}" fetch --depth 1 origin \
        "refs/tags/${SENTRY_SELF_HOSTED_VERSION}:refs/tags/${SENTRY_SELF_HOSTED_VERSION}"
    git -C "${SENTRY_DIR}" checkout --force "${SENTRY_SELF_HOSTED_VERSION}"
    if ! git -C "${SENTRY_DIR}" stash pop; then
        echo "Could not reapply local Sentry changes after upgrading the source checkout." >&2
        exit 1
    fi
    rm -f "${DATA_DIR}/install-complete"
    printf '%s\n' "${SENTRY_SELF_HOSTED_VERSION}" > "${DATA_DIR}/source-version"
fi

nginx_config="${SENTRY_DIR}/nginx.conf"
if grep -Fq "proxy_set_header X-Forwarded-Proto \$scheme;" "${nginx_config}"; then
    sed -i "s|proxy_set_header X-Forwarded-Proto \$scheme;|proxy_set_header X-Forwarded-Proto \$http_x_forwarded_proto;|" \
        "${nginx_config}"
elif ! grep -Fq "proxy_set_header X-Forwarded-Proto \$http_x_forwarded_proto;" "${nginx_config}"; then
    echo "The upstream Nginx configuration has an unsupported X-Forwarded-Proto setting." >&2
    exit 1
fi

dockerd --host=unix:///var/run/docker.sock --storage-driver=overlay2 &
DOCKERD_PID=$!

docker_ready=0
for _ in $(seq 1 120); do
    if docker info >/dev/null 2>&1; then
        docker_ready=1
        break
    fi
    if ! kill -0 "${DOCKERD_PID}" 2>/dev/null; then
        echo "Docker daemon exited before becoming ready." >&2
        wait "${DOCKERD_PID}"
    fi
    sleep 2
done
if [[ "${docker_ready}" -ne 1 ]]; then
    echo "Docker daemon did not become ready within 240 seconds." >&2
    exit 1
fi

cd "${SENTRY_DIR}"
if [[ ! -f "${DATA_DIR}/install-complete" ]]; then
    run_managed ./install.sh --skip-user-creation --no-report-self-hosted-issues
    touch "${DATA_DIR}/install-complete"
fi

COMPOSE_STARTED=1
run_managed docker compose up --detach --wait
run_managed haproxy -W -db -f /etc/haproxy/haproxy.cfg
