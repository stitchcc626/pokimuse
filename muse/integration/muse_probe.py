#!/usr/bin/env python3
"""Read-only health probe for the pokimuse Muse stack (no real accounts or keys).

Checks:
  * relay  GET /healthz and web console /app/
  * hub    WS /v1/hub rejects an invalid placeholder key (auth path, no account)
  * agent  GET /api/health, optional Bearer auth check with server_token
  * static Web UI index.html, manifest and referenced /assets/* files

Run with the repo-local venv: muse/bin/muse-web.sh probe (or muse-smoke.sh).
Never prints access tokens; exit code 0 only when every requested check passes.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

DEFAULT_RELAY = os.environ.get("MUSE_RELAY_URL", "http://127.0.0.1:8787")
DEFAULT_AGENT = "http://127.0.0.1:8788"


def _opener():
    # Loopback probes must bypass environment HTTP proxies.
    return urllib.request.build_opener(urllib.request.ProxyHandler({}))


def http_get(url: str, headers: dict[str, str] | None = None, timeout: float = 8.0):
    req = urllib.request.Request(url, headers=headers or {}, method="GET")
    try:
        with _opener().open(req, timeout=timeout) as resp:
            return resp.status, dict(resp.headers), resp.read()
    except urllib.error.HTTPError as exc:
        return exc.code, dict(exc.headers), exc.read()
    except Exception as exc:  # noqa: BLE001 - reported as a failed check
        return 0, {}, str(exc).encode("utf-8", "replace")


def check_relay(relay_url: str) -> dict[str, Any]:
    out: dict[str, Any] = {"ok": False, "url": relay_url}
    status, _headers, body = http_get(relay_url.rstrip("/") + "/healthz")
    out["health_status"] = status
    if status == 200:
        try:
            payload = json.loads(body)
            out["ok"] = bool(payload.get("ok"))
            out["version"] = payload.get("version")
            out["paused"] = payload.get("paused")
        except ValueError:
            out["error"] = "healthz is not JSON"
    else:
        out["error"] = body[:200].decode("utf-8", "replace")

    cstatus, _ch, cbody = http_get(relay_url.rstrip("/") + "/app/")
    out["console_status"] = cstatus
    out["console_ok"] = cstatus == 200 and b"<html" in cbody.lower()
    out["ok"] = bool(out.get("ok")) and out["console_ok"]
    return out


def check_hub(relay_url: str) -> dict[str, Any]:
    """Connect to /v1/hub and send a hello with a placeholder (invalid) key.

    A correctly configured relay answers with an error frame and closes with 4001.
    No account, key, or network egress is involved.
    """
    out: dict[str, Any] = {"ok": False}
    ws_url = re.sub(r"^http", "ws", relay_url.rstrip("/")) + "/v1/hub"
    out["url"] = ws_url
    try:
        from websockets.exceptions import ConnectionClosed
        from websockets.sync.client import connect
    except Exception as exc:  # noqa: BLE001
        out["error"] = f"websockets client unavailable: {exc}"
        return out
    hello = {
        "type": "hello",
        "key": "nm_placeholder_invalid_key_for_probe",
        "device": {"id": "probe-noauth", "kind": "web", "name": "probe"},
    }
    error_frame: dict[str, Any] | None = None
    close_code: int | None = None
    try:
        with connect(ws_url, open_timeout=6, close_timeout=2) as ws:
            ws.send(json.dumps(hello))
            try:
                raw = ws.recv(timeout=6)
                if isinstance(raw, bytes):
                    raw = raw.decode("utf-8", "replace")
                parsed = json.loads(raw)
                if isinstance(parsed, dict) and parsed.get("type") == "error":
                    error_frame = parsed
            except ConnectionClosed as exc:
                close_code = exc.rcvd.code if exc.rcvd is not None else None
            if close_code is None:
                try:
                    ws.recv(timeout=3)
                except ConnectionClosed as exc:
                    close_code = exc.rcvd.code if exc.rcvd is not None else None
    except Exception as exc:  # noqa: BLE001
        out["error"] = f"{type(exc).__name__}: {exc}"
        return out
    out["error_frame"] = {
        "type": "error",
        "code": (error_frame or {}).get("code"),
    } if error_frame else None
    out["close_code"] = close_code
    # 4001 = bad_key/unauthenticated key rejection. 4000 hello expected is also a
    # valid proof the socket is live, but the invalid-key path must be 4001.
    out["ok"] = bool(error_frame) and close_code == 4001
    return out


def check_agent(agent_url: str, token_file: str | None, skip_auth: bool) -> dict[str, Any]:
    out: dict[str, Any] = {"ok": False, "url": agent_url}
    status, _headers, body = http_get(agent_url.rstrip("/") + "/api/health")
    out["health_status"] = status
    if status != 200:
        out["error"] = body[:200].decode("utf-8", "replace")
        return out
    try:
        payload = json.loads(body)
    except ValueError:
        out["error"] = "health is not JSON"
        return out
    out["health"] = {"ok": payload.get("ok"), "version": payload.get("version"), "auth": payload.get("auth")}
    if payload.get("ok") is not True:
        return out
    auth = bool(payload.get("auth"))
    if skip_auth:
        out["ok"] = True
        return out
    token = ""
    if token_file:
        try:
            token = Path(token_file).read_text("utf-8").strip()
        except OSError as exc:
            out["error"] = f"cannot read token file: {exc}"
            return out
    if auth:
        anon_status, _h, _b = http_get(agent_url.rstrip("/") + "/api/state")
        out["unauthenticated_state_status"] = anon_status
        if anon_status != 401:
            out["error"] = f"expected 401 without token, got {anon_status}"
            return out
        if not token:
            out["error"] = "agent requires auth but no token_file was given"
            return out
        st, _h, b = http_get(
            agent_url.rstrip("/") + "/api/state",
            headers={"Authorization": f"Bearer {token}"},
        )
        out["authenticated_state_status"] = st
        if st != 200:
            out["error"] = f"authorized /api/state returned {st}: {b[:120].decode('utf-8', 'replace')}"
            return out
    else:
        st, _h, _b = http_get(agent_url.rstrip("/") + "/api/state")
        out["unauthenticated_state_status"] = st
        if st != 200:
            out["error"] = f"/api/state without auth returned {st}"
            return out
    out["ok"] = True
    return out


def check_static(agent_url: str) -> dict[str, Any]:
    out: dict[str, Any] = {"ok": False, "assets": []}
    status, headers, body = http_get(agent_url.rstrip("/") + "/")
    out["index_status"] = status
    if status != 200:
        out["error"] = body[:160].decode("utf-8", "replace")
        return out
    html = body.decode("utf-8", "replace")
    out["content_type"] = headers.get("Content-Type") or headers.get("content-type")
    if '<div id="root">' not in html:
        out["error"] = "index.html has no #root mount point"
        return out
    refs = sorted(set(re.findall(r'(?:src|href)="(/[^"]+)"', html)))
    wanted = [r for r in refs if r.startswith("/assets/") or r.endswith((".webmanifest", ".svg", ".png"))]
    assets: list[dict[str, Any]] = []
    ok = bool(any(r.startswith("/assets/") and r.endswith(".js") for r in wanted))
    for ref in wanted:
        ast, ah, ab = http_get(agent_url.rstrip("/") + ref)
        assets.append({"path": ref, "status": ast, "bytes": len(ab)})
        if ast != 200 or not ab:
            ok = False
    out["assets"] = assets
    out["ok"] = ok
    if not ok and "error" not in out:
        out["error"] = "index.html references missing or empty Web UI assets"
    return out


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Read-only Muse stack probe")
    ap.add_argument("--relay-url", default=DEFAULT_RELAY)
    ap.add_argument("--agent-url", default=DEFAULT_AGENT)
    ap.add_argument("--agent-token-file", default="")
    ap.add_argument("--skip-relay", action="store_true")
    ap.add_argument("--skip-hub", action="store_true")
    ap.add_argument("--skip-agent", action="store_true")
    ap.add_argument("--skip-static", action="store_true")
    ap.add_argument("--skip-auth", action="store_true")
    args = ap.parse_args(argv)

    result: dict[str, Any] = {}
    if not args.skip_relay:
        result["relay"] = check_relay(args.relay_url)
    if not args.skip_hub:
        result["hub_auth"] = check_hub(args.relay_url)
    if not args.skip_agent:
        result["agent"] = check_agent(args.agent_url, args.agent_token_file or None, args.skip_auth)
    if not args.skip_static:
        result["static"] = check_static(args.agent_url)

    passed = all(bool(v.get("ok")) for v in result.values()) if result else False
    print(json.dumps({"ok": passed, "checks": result}, ensure_ascii=False, indent=2))
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
