# Sentry Kubernetes

This repository packages the official [Sentry self-hosted](https://develop.sentry.dev/self-hosted/) Docker Compose stack inside one privileged Kubernetes Pod. HAProxy accepts HTTP traffic in the Pod and forwards it to Sentry's Compose-published port.

This is a proof-of-concept deployment shape, not a recommended production architecture. The Pod runs a nested Docker daemon and the entire Sentry cluster as sibling containers; it has a large failure domain and requires privileged-container permissions.

## Build and publish

The [publish-container workflow](.github/workflows/publish-container.yml) builds the image for `linux/amd64` on pull requests (without publishing) and publishes it to GHCR on pushes to `main` and `v*` tags. Pushes to `main` publish `main`, `latest`, and a commit-SHA tag. A release tag such as `v26.11.0` publishes both `v26.11.0` and `26.11.0`, matching the image reference in `k8s/sentry.yaml`.

The image pins the Sentry self-hosted source to `26.11.0` by default. Update the Dockerfile build-argument default when changing the upstream Sentry release, then publish the corresponding repository tag. GitHub packages are private by default; make the GHCR package public for unauthenticated Kubernetes pulls, or configure an `imagePullSecret`.

To build and publish manually:

```sh
docker build \
  --build-arg SENTRY_SELF_HOSTED_VERSION=26.11.0 \
  -t ghcr.io/jenkins0dev/sentry-kubernetes:26.11.0 .
docker push ghcr.io/jenkins0dev/sentry-kubernetes:26.11.0
```

Update the image reference in `k8s/sentry.yaml` if publishing to a different registry, then deploy:

```sh
kubectl apply -f k8s/sentry.yaml
```

The StatefulSet creates one Pod and two persistent volume claims: 100 GiB for Docker's nested image/volume store and 5 GiB for the Sentry checkout and generated configuration. Choose a CSI storage class that supports the nested Docker `overlay2` storage driver and provides suitable I/O performance. Back up both claims before upgrades or other maintenance.

## Requirements and operations

* The upstream minimum is 4 CPU cores, 16 GiB RAM, and 20 GiB free disk; upstream recommends 32 GiB RAM. The manifest requests 4 CPU/16 GiB and permits up to 8 CPU/32 GiB.
* Current ClickHouse images require x86-64-v3 CPU features (including AVX2). The manifest requires an AMD64 node labeled `sentry-kubernetes.io/x86-64-v3=true`; after verifying a node, label it with `kubectl label node <node-name> sentry-kubernetes.io/x86-64-v3=true`.
* The Pod must run privileged to start Docker-in-Docker. Cluster policy must allow privileged workloads.
* The first start runs Sentry's installer and downloads/builds the Compose services, so readiness may take several minutes. It skips interactive user creation and upstream installer telemetry. Create the first Sentry user through the Sentry UI after startup.
* Access the ClusterIP Service on port 80. For external access, configure an Ingress or other TLS-terminating proxy to overwrite/set `X-Forwarded-Proto` and `X-Forwarded-For`. The startup script adjusts the bundled Nginx config to carry the trusted forwarded-protocol header through to Sentry.
* The image and nested Compose stack must be upgraded together. Review upstream release notes and back up both persistent claims before updating the image. On a version change, startup checks out the new upstream tag, reapplies local Git changes, and reruns the Sentry installer for migrations. If Git cannot reapply local changes, startup fails and reports the error; resolve it in the persisted checkout before restarting.
* The Docker daemon API is only exposed on its local Unix socket inside the Pod. Do not expose that socket or grant additional workloads access to it.

The startup, readiness, and liveness probes use Sentry's `/_health/` endpoint through HAProxy.
