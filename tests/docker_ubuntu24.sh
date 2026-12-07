#!/usr/bin/env bash
# Optional: run the offline test suites inside a clean ubuntu:24.04 container (the closest check to WSL Ubuntu 24.04 that needs no Windows).
# GATED on a running Docker daemon: it asks `docker info` and, if the daemon is not answering, says so and exits 0 having done nothing.
# It never starts Docker or its daemon. It mounts this repository read-only and installs only what the tests need INSIDE the container
# (apt in the container, not on this machine). Needs the network inside the container for apt. Run: bash tests/docker_ubuntu24.sh
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
IMAGE="${INFRA_DOCKER_IMAGE:-ubuntu:24.04}"
if ! command -v docker >/dev/null 2>&1; then echo "skip - docker is not installed: nothing run"; exit 0; fi
if ! docker info >/dev/null 2>&1; then echo "skip - no Docker daemon is answering (this script does not start one): nothing run"; exit 0; fi
echo "running the offline suites in $IMAGE (repository mounted read-only at /src)"
exec docker run --rm -v "$ROOT:/src:ro" "$IMAGE" bash -c '
  set -e
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq && apt-get install -y -qq git python3 python3.12 curl diffutils procps >/dev/null
  cp -R /src /work && cd /work
  git config --global user.email t@t && git config --global user.name t
  rc=0
  for t in test_stack test_finndaemon test_deploy test_setup; do echo "== $t"; bash tests/$t.sh || rc=1; done
  exit $rc
'
