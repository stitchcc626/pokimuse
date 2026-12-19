"""Offline smoke tests for the Muse integration layer.

No real third-party accounts, API keys, or outbound network calls are used:
* relay runs with CODE_SENDER=log, GITHUB_COLLECT=0, RECORD_TURNS=0 and a temp SQLite DB
* the agent runs on 127.0.0.1 with an empty LLM config and a temp data directory
* the hub check only sends a placeholder invalid key to WS /v1/hub
"""
from __future__ import annotations

import json
import os
import re
import signal
import socket
import subprocess
import sys
import time
import tomllib
import urllib.parse
from pathlib import Path

import httpx
import pytest

ROOT = Path(__file__).resolve().parents[2]
MUSE_DIR = ROOT / "muse"
BIN_DIR = MUSE_DIR / "bin"
UPSTREAM = ROOT / "third_party" / "nanoMuse"
CONFIG = MUSE_DIR / "config" / "muse.example.toml"


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def http_get(url: str, headers: dict[str, str] | None = None) -> httpx.Response:
    with httpx.Client(trust_env=False, timeout=5.0) as client:
        return client.get(url, headers=headers or {})


def wait_health(url: str, proc: subprocess.Popen[bytes], log_path: Path, seconds: float = 60.0) -> dict:
    deadline = time.monotonic() + seconds
    last = ""
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            tail = log_path.read_text("utf-8", "replace")[-1500:] if log_path.exists() else ""
            raise AssertionError(f"process exited early ({proc.returncode}):\n{tail}")
        try:
            resp = http_get(url)
            if resp.status_code == 200:
                return resp.json()
            last = f"{resp.status_code}: {resp.text[:200]}"
        except Exception as exc:  # noqa: BLE001
            last = str(exc)
        time.sleep(0.25)
    tail = log_path.read_text("utf-8", "replace")[-1500:] if log_path.exists() else ""
    raise AssertionError(f"timeout waiting for {url} ({last}):\n{tail}")


def stop(proc: subprocess.Popen[bytes]) -> None:
    if proc.poll() is not None:
        return
    try:
        os.killpg(os.getpgid(proc.pid), signal.SIGTERM)
    except ProcessLookupError:
        return
    try:
        proc.wait(timeout=12)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(os.getpgid(proc.pid), signal.SIGKILL)
        except ProcessLookupError:
            pass
        proc.wait(timeout=10)


def base_env(tmp_path: Path, **extra: str) -> dict[str, str]:
    env = os.environ.copy()
    env.update(
        {
            "MUSE_RUNTIME_DIR": str(tmp_path / "runtime"),
            "MUSE_RELAY_HOST": "127.0.0.1",
            "MUSE_AGENT_HOST": "127.0.0.1",
            "NANOMUSE_NO_UPDATE_CHECK": "1",
            "NO_PROXY": "127.0.0.1,localhost",
            "no_proxy": "127.0.0.1,localhost",
        }
    )
    env.pop("MUSE_NO_AUTH", None)
    env.pop("CLOUD_SECRET", None)
    env.pop("CLOUD_ADMIN_TOKEN", None)
    env.pop("MUSE_ALLOW_NON_LOOPBACK", None)
    env.update(extra)
    return env


def run_script(script: str, args: list[str], env: dict[str, str], timeout: float = 20.0) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["bash", str(BIN_DIR / script), *args],
        cwd=str(ROOT),
        env=env,
        capture_output=True,
        text=True,
        timeout=timeout,
    )


def test_upstream_python_syntax() -> None:
    """Every upstream Python module parses with the locked interpreter (no .pyc written)."""
    roots = [UPSTREAM / "nanomuse", UPSTREAM / "cloud" / "nanomuse_cloud"]
    files = [path for root in roots for path in sorted(root.rglob("*.py"))]
    assert len(files) > 100
    for path in files:
        source = path.read_text("utf-8")
        compile(source, str(path), "exec")
    for script in sorted((MUSE_DIR / "bin").glob("*.sh")):
        assert subprocess.run(["bash", "-n", str(script)]).returncode == 0, script


def test_core_imports_and_channel_modules() -> None:
    """Core agent/relay imports and the four chat-channel module paths resolve offline."""
    code = r"""
import importlib, importlib.util, json
from pathlib import Path
import nanomuse
import nanomuse.cli
import nanomuse.server
import nanomuse.server.api
import nanomuse.hub.client
import nanomuse.hub.service
import nanomuse_cloud
import nanomuse_cloud.api
from nanomuse.channels.manager import CHANNEL_TYPES
out = {"channels": []}
for cls in CHANNEL_TYPES:
    mod = importlib.import_module(f"nanomuse.channels.{cls.name}")
    assert Path(mod.__file__).is_file()
    out["channels"].append({
        "name": cls.name,
        "module": str(Path(mod.__file__).resolve()),
        "sdk": getattr(cls, "sdk_module", ""),
        "sdk_installed": bool(importlib.util.find_spec(cls.sdk_module)) if getattr(cls, "sdk_module", "") else True,
    })
print(json.dumps(out))
"""
    env = os.environ.copy()
    env["PYTHONPATH"] = f"{UPSTREAM}:{UPSTREAM / 'cloud'}" + (os.pathsep + env["PYTHONPATH"] if env.get("PYTHONPATH") else "")
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    result = subprocess.run([sys.executable, "-c", code], env=env, capture_output=True, text=True, timeout=90)
    assert result.returncode == 0, result.stderr
    data = json.loads(result.stdout)
    names = {c["name"]: c for c in data["channels"]}
    assert set(names) == {"feishu", "dingtalk", "wecom", "telegram"}
    for entry in names.values():
        assert entry["module"].endswith(f"channels/{entry['name']}.py")
    # Telegram has no optional SDK; the other vendors are imported lazily and need no SDK here.
    assert names["feishu"]["sdk"] == "lark_oapi"
    assert names["dingtalk"]["sdk"] == "dingtalk_stream"
    assert names["wecom"]["sdk"] == "wecom_aibot_sdk"
    assert names["telegram"]["sdk"] == ""


def test_example_config_is_local_and_secret_free() -> None:
    with CONFIG.open("rb") as fh:
        cfg = tomllib.load(fh)
    assert cfg["server"]["host"] == "127.0.0.1"
    assert cfg["server"]["port"] == 8788
    assert cfg["server"]["auth"] is True
    assert cfg["server"]["token"] == ""
    assert cfg["server"]["cors_origins"] == []
    assert cfg["server"]["update_check"] is False
    assert cfg["cloud"]["base_url"] == "http://127.0.0.1:8787"
    assert cfg["hub"]["enabled"] is True
    raw = CONFIG.read_text("utf-8")
    for marker in ("sk-", "nm_live", "Bearer "):
        assert marker not in raw
    channels = (MUSE_DIR / "config" / "channels.example.toml").read_text("utf-8")
    for name in ("feishu", "dingtalk", "wecom", "telegram"):
        assert f"[channels.{name}]" in channels
    assert "enabled = false" in channels
    assert "allow_from" in channels


def test_script_bind_safety_gates(tmp_path: Path) -> None:
    env = base_env(tmp_path)
    r = run_script("muse-agent.sh", ["serve"], {**env, "MUSE_AGENT_HOST": "0.0.0.0", "MUSE_AGENT_PORT": str(free_port())})
    assert r.returncode != 0
    assert "refusing to bind" in r.stderr

    r = run_script(
        "muse-agent.sh",
        ["serve"],
        {**env, "MUSE_AGENT_HOST": "0.0.0.0", "MUSE_AGENT_PORT": str(free_port()), "MUSE_ALLOW_NON_LOOPBACK": "1", "MUSE_NO_AUTH": "1"},
    )
    assert r.returncode != 0
    assert "allowed only on 127.0.0.1" in r.stderr

    r = run_script("muse-relay.sh", ["serve"], {**env, "MUSE_RELAY_HOST": "0.0.0.0", "MUSE_RELAY_PORT": str(free_port())})
    assert r.returncode != 0
    assert "refusing to bind" in r.stderr

    r = run_script("muse-relay.sh", ["serve"], {**env, "MUSE_RELAY_HOST": "0.0.0.0", "MUSE_RELAY_PORT": str(free_port()), "MUSE_ALLOW_NON_LOOPBACK": "1"})
    assert r.returncode != 0
    assert "requires CLOUD_SECRET" in r.stderr

    r = run_script(
        "muse-relay.sh",
        ["serve"],
        {
            **env,
            "MUSE_RELAY_HOST": "0.0.0.0",
            "MUSE_RELAY_PORT": str(free_port()),
            "MUSE_ALLOW_NON_LOOPBACK": "1",
            "CLOUD_SECRET": "placeholder-not-a-real-secret",
        },
    )
    assert r.returncode != 0
    assert "requires CLOUD_ADMIN_TOKEN" in r.stderr


def test_relay_health_console_and_hub_auth(tmp_path: Path) -> None:
    from websockets.exceptions import ConnectionClosed
    from websockets.sync.client import connect

    port = free_port()
    relay_url = f"http://127.0.0.1:{port}"
    log_path = tmp_path / "relay.log"
    env = base_env(
        tmp_path,
        MUSE_RELAY_PORT=str(port),
        MUSE_RELAY_URL=relay_url,
        CLOUD_DB=str(tmp_path / "relay" / "cloud.db"),
        CODE_SENDER="log",
        GITHUB_COLLECT="0",
        RECORD_TURNS="0",
    )
    with log_path.open("wb") as log:
        proc = subprocess.Popen(
            ["bash", str(BIN_DIR / "muse-relay.sh"), "serve"],
            cwd=str(ROOT),
            env=env,
            stdout=log,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )
        try:
            health = wait_health(relay_url + "/healthz", proc, log_path)
            assert health["ok"] is True
            assert health.get("version")
            console = http_get(relay_url + "/app/")
            assert console.status_code == 200
            assert "html" in console.text.lower()

            # Device hub exists and rejects an unknown key with error frame + close 4001.
            error_code = None
            close_code = None
            with connect(relay_url.replace("http", "ws") + "/v1/hub", open_timeout=6, close_timeout=2) as ws:
                ws.send(json.dumps({"type": "hello", "key": "nm_placeholder_invalid_probe_key", "device": {"id": "probe", "kind": "web", "name": "probe"}}))
                try:
                    frame = json.loads(ws.recv(timeout=6))
                    if frame.get("type") == "error":
                        error_code = frame.get("code")
                except ConnectionClosed as exc:
                    close_code = exc.rcvd.code if exc.rcvd is not None else None
                if close_code is None:
                    try:
                        ws.recv(timeout=3)
                    except ConnectionClosed as exc:
                        close_code = exc.rcvd.code if exc.rcvd is not None else None
            assert error_code, "hub did not answer the placeholder hello with an error frame"
            assert close_code == 4001
        finally:
            stop(proc)


def test_agent_auth_static_assets_and_token_redaction(tmp_path: Path) -> None:
    port = free_port()
    relay_port = free_port()
    agent_url = f"http://127.0.0.1:{port}"
    log_path = tmp_path / "agent.log"
    env = base_env(
        tmp_path,
        MUSE_AGENT_PORT=str(port),
        MUSE_RELAY_PORT=str(relay_port),
        MUSE_RELAY_URL=f"http://127.0.0.1:{relay_port}",
        MUSE_NO_AUTH="0",
    )
    with log_path.open("wb") as log:
        proc = subprocess.Popen(
            ["bash", str(BIN_DIR / "muse-agent.sh"), "serve"],
            cwd=str(ROOT),
            env=env,
            stdout=log,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )
        try:
            health = wait_health(agent_url + "/api/health", proc, log_path, seconds=75)
            assert health["ok"] is True
            assert health["auth"] is True

            token_file = tmp_path / "runtime" / "agent-data" / "server_token"
            deadline = time.monotonic() + 10
            while not token_file.exists() and time.monotonic() < deadline:
                time.sleep(0.1)
            assert token_file.exists(), "server_token was not created"
            token = token_file.read_text("utf-8").strip()
            assert len(token) >= 16

            # Auth gate: /api/state is 401 without the bearer token and 200 with it.
            assert http_get(agent_url + "/api/state").status_code == 401
            state = http_get(agent_url + "/api/state", headers={"Authorization": f"Bearer {token}"})
            assert state.status_code == 200
            assert isinstance(state.json(), dict)

            # Web UI: index.html plus every referenced /assets/* file is present and non-empty.
            index = http_get(agent_url + "/")
            assert index.status_code == 200
            assert '<div id="root">' in index.text
            refs = sorted(set(re.findall(r'(?:src|href)="(/[^"]+)"', index.text)))
            assets = [r for r in refs if r.startswith("/assets/")]
            assert any(a.endswith(".js") for a in assets)
            for ref in assets:
                res = http_get(agent_url + ref)
                assert res.status_code == 200, ref
                assert len(res.content) > 1000, ref
            manifest = http_get(agent_url + "/manifest.webmanifest")
            assert manifest.status_code == 200
            assert "name" in manifest.json()

            # The launcher must redact the token from captured stdout/stderr.
            time.sleep(0.5)
            log_text = log_path.read_text("utf-8", "replace")
            assert token not in log_text, "access token leaked into launcher log"
            assert "#token=[redacted]" in log_text

            # Probe script agrees with the live agent.
            probe = subprocess.run(
                [
                    sys.executable,
                    str(MUSE_DIR / "integration" / "muse_probe.py"),
                    "--agent-url", agent_url,
                    "--agent-token-file", str(token_file),
                    "--skip-relay", "--skip-hub",
                ],
                env={**os.environ, "PYTHONDONTWRITEBYTECODE": "1"},
                capture_output=True,
                text=True,
                timeout=30,
            )
            assert probe.returncode == 0, probe.stdout + probe.stderr
            assert json.loads(probe.stdout)["ok"] is True
        finally:
            stop(proc)
