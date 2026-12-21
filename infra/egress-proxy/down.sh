#!/usr/bin/env bash
docker rm -f factory-proxy >/dev/null 2>&1 || true
docker network rm factory-agents factory-egress >/dev/null 2>&1 || true
