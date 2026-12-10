#!/usr/bin/env python3
# Created by Василий Маслов on 17.11.2026.
"""Check Mimic and optionally reload MCP on the Codex App Server that owns a chat."""

import argparse
from base64 import b64encode
import contextlib
from hashlib import sha1
import json
import os
from pathlib import Path
import select
import socket
import stat
import struct
import subprocess
import time
import uuid


PLUGIN_ID = "mimic@mimic-desktop"
SERVER_NAME = "mimic"
MIMIC_HELPER = Path("/Applications/Mimic.app/Contents/Helpers/MimicMCP")
REPLY_LIMIT = 4 * 1024 * 1024


class ReconnectError(Exception):
    """Stable status for callers. Protocol payloads and subprocess output stay private."""


class RPC:
    """Correlate each reply without promoting unrelated host notifications to results."""

    def __init__(self, transport, mcp=False):
        self.transport = transport
        self.mcp = mcp
        self.request_id = 0

    def send(self, method, params=None, identifier=None):
        message = {"method": method}
        if self.mcp:
            message["jsonrpc"] = "2.0"
        if params is not None:
            message["params"] = params
        if identifier is not None:
            message["id"] = identifier
        self.transport.send(json.dumps(message).encode())

    def request(self, method, params=None, timeout=10):
        self.request_id += 1
        identifier = self.request_id
        self.send(method, params, identifier)
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            message = json.loads(self.transport.receive(deadline))
            if not isinstance(message, dict):
                raise ReconnectError("invalidReply")
            if message.get("id") == identifier:
                if "error" in message:
                    raise ReconnectError("requestRejected")
                value = message.get("result")
                if not isinstance(value, dict):
                    raise ReconnectError("invalidReply")
                return value
        raise ReconnectError("replyTimeout")


class HelperPipe:
    """Only MCP fixture discovery uses newline framing."""

    def __init__(self, process):
        self.process = process
        self.buffer = bytearray()

    def send(self, payload):
        self.process.stdin.write(payload + b"\n")
        self.process.stdin.flush()

    def receive(self, deadline):
        while time.monotonic() < deadline:
            line, separator, remainder = self.buffer.partition(b"\n")
            if separator:
                self.buffer = remainder
                return line
            if not select.select([self.process.stdout], [], [], max(0, deadline - time.monotonic()))[0]:
                break
            chunk = os.read(self.process.stdout.fileno(), 65536)
            if not chunk:
                raise ReconnectError("connectionClosed")
            self.buffer.extend(chunk)
            if len(self.buffer) > REPLY_LIMIT:
                raise ReconnectError("replyTooLarge")
        raise ReconnectError("replyTimeout")


class UnixWebSocket:
    """Codex's local control socket uses WebSocket text frames over Unix, without extensions."""

    def __init__(self, endpoint):
        self.endpoint = endpoint
        self.buffer = bytearray()
        key = b64encode(os.urandom(16))
        self.endpoint.sendall(
            b"GET / HTTP/1.1\r\nHost: localhost\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n"
            b"Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: " + key + b"\r\n\r\n"
        )
        deadline = time.monotonic() + 5
        while b"\r\n\r\n" not in self.buffer:
            self.buffer.extend(self.read(deadline))
            if len(self.buffer) > 16384:
                raise ReconnectError("invalidUpgrade")
        header, _, self.buffer = self.buffer.partition(b"\r\n\r\n")
        status, *lines = bytes(header).split(b"\r\n")
        fields = {name.lower(): value.strip() for name, _, value in (line.partition(b":") for line in lines)}
        accept = b64encode(sha1(key + b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest())
        if status.split()[1:2] != [b"101"] or fields.get(b"sec-websocket-accept") != accept:
            raise ReconnectError("invalidUpgrade")

    def read(self, deadline):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise ReconnectError("replyTimeout")
        self.endpoint.settimeout(remaining)
        try:
            chunk = self.endpoint.recv(65536)
        except socket.timeout:
            raise ReconnectError("replyTimeout") from None
        if not chunk:
            raise ReconnectError("connectionClosed")
        return chunk

    def take(self, count, deadline):
        while len(self.buffer) < count:
            self.buffer.extend(self.read(deadline))
        value = bytes(self.buffer[:count])
        del self.buffer[:count]
        return value

    def send(self, payload, opcode=1):
        length = len(payload)
        if length < 126:
            header = bytes([0x80 | opcode, 0x80 | length])
        elif length <= 65535:
            header = bytes([0x80 | opcode, 0xfe]) + struct.pack(">H", length)
        else:
            header = bytes([0x80 | opcode, 0xff]) + struct.pack(">Q", length)
        key = os.urandom(4)
        masked = bytes(value ^ key[index % 4] for index, value in enumerate(payload))
        self.endpoint.settimeout(5)
        self.endpoint.sendall(header + key + masked)

    def receive(self, deadline):
        payload = bytearray()
        started = False
        while time.monotonic() < deadline:
            head, length = self.take(2, deadline)
            final, opcode = bool(head & 0x80), head & 0x0f
            if head & 0x70 or length & 0x80:
                raise ReconnectError("invalidFrame")
            if length >= 126:
                length = int.from_bytes(self.take(2 if length == 126 else 8, deadline), "big")
            if len(payload) + length > REPLY_LIMIT:
                raise ReconnectError("replyTooLarge")
            if opcode == 8:
                raise ReconnectError("connectionClosed")
            if opcode in (9, 10):
                if not final or length > 125:
                    raise ReconnectError("invalidFrame")
                data = self.take(length, deadline)
                if opcode == 9:
                    self.send(data, opcode=10)
                continue
            if opcode != (0 if started else 1):
                raise ReconnectError("invalidFrame")
            started = True
            payload.extend(self.take(length, deadline))
            if final:
                return payload
        raise ReconnectError("replyTimeout")


@contextlib.contextmanager
def helper_connection(helper):
    with subprocess.Popen([str(helper), "--codex-stdio", "--fixture"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as process:
        try:
            yield RPC(HelperPipe(process), mcp=True)
        finally:
            process.stdin.close()
            try:
                process.wait(timeout=2)
            except subprocess.TimeoutExpired:
                process.terminate()
                try:
                    process.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()


def default_socket():
    codex_home = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex")
    return codex_home / "app-server-control/app-server-control.sock"


def verify_socket(path):
    try:
        owner = path.lstat().st_uid
        # Codex can publish a symlink to a shorter, private Unix socket path.
        info = path.stat()
    except FileNotFoundError:
        raise ReconnectError("noControlSocket") from None
    if not stat.S_ISSOCK(info.st_mode) or owner != os.getuid() or info.st_uid != os.getuid():
        raise ReconnectError("invalidControlSocket")


@contextlib.contextmanager
def host_connection(path):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as endpoint:
        endpoint.settimeout(5)
        endpoint.connect(str(path.resolve()))
        yield RPC(UnixWebSocket(endpoint))


def expected_schemas(helper):
    """The installed helper serves its actual schemas in fixture mode without running Mimic actions."""
    if not os.access(helper, os.X_OK):
        raise ReconnectError("mimicNotInstalled")
    with helper_connection(helper) as rpc:
        rpc.request("initialize", {
            "protocolVersion": "2025-11-25", "capabilities": {},
            "clientInfo": {"name": "mimic-reconnect-check", "version": "1"},
        })
        rpc.send("notifications/initialized")
        tools = rpc.request("tools/list").get("tools", [])
    if not isinstance(tools, list) or any(
        not isinstance(tool, dict) or not isinstance(tool.get("name"), str)
        or not isinstance(tool.get("inputSchema"), dict) for tool in tools
    ):
        raise ReconnectError("invalidInstalledCatalogue")
    schemas = {tool["name"]: tool["inputSchema"] for tool in tools if is_agent_tool(tool)}
    if "get_agent_state" not in schemas:
        raise ReconnectError("invalidInstalledCatalogue")
    return schemas


def status(rpc, scope):
    entries = rpc.request("mcpServerStatus/list", scope).get("data", [])
    if not isinstance(entries, list):
        raise ReconnectError("invalidHostCatalogue")
    server = next((value for value in entries if isinstance(value, dict) and value.get("name") == SERVER_NAME), None)
    if not server or server.get("pluginId") != PLUGIN_ID:
        raise ReconnectError("mimicPluginNotFoundInChat")
    return server


def is_agent_tool(tool):
    return (tool.get("_meta") or {}).get("ui", {}).get("visibility") != ["app"]


def verify(rpc, scope, expected, server):
    tools = server.get("tools", {})
    if not isinstance(tools, dict) or any(not isinstance(tool, dict) for tool in tools.values()):
        raise ReconnectError("invalidHostCatalogue")
    actual = {name: tool for name, tool in tools.items() if is_agent_tool(tool)}
    missing = sorted(name for name in expected if name not in actual)
    changed = sorted(name for name in expected if name in actual and actual[name].get("inputSchema") != expected[name])
    extra = sorted(name for name in actual if name not in expected)
    freshness = "unknown"
    if "get_agent_state" in actual:
        try:
            reply = rpc.request("mcpServer/tool/call", {
                "threadId": scope["threadId"], "server": SERVER_NAME,
                "tool": "get_agent_state", "arguments": {},
            })
            if not reply.get("isError"):
                delivery = (reply.get("structuredContent") or {}).get("delivery", {})
                if delivery.get("compatibility") == "compatible":
                    freshness = delivery.get("helperFreshness", "unknown")
        except ReconnectError:
            pass
    return {
        "verified": freshness == "current" and not missing and not changed and not extra,
        "helperFreshness": freshness, "missingTools": missing, "changedInputSchemas": changed, "extraTools": extra,
    }


def reconnect(rpc, thread_id, expected, reload_host):
    """Reload at most once and prove freshness for the original chat, never a new connection."""
    scope = {"threadId": thread_id, "serverName": SERVER_NAME, "detail": "toolsAndAuthOnly"}
    before = verify(rpc, scope, expected, status(rpc, scope))
    if before["verified"]:
        return {"status": "alreadyCurrent", "reloadRequested": False, **before}
    if not reload_host:
        return {"status": "staleOrUnverified", "reloadRequested": False, **before}

    try:
        rpc.request("config/mcpServer/reload")
    except ReconnectError as error:
        outcome = "reloadRejected" if str(error) == "requestRejected" else "reloadOutcomeUnknown"
        return {"status": outcome, "reloadRequested": True, "verified": False}
    except (OSError, ValueError):
        return {"status": "reloadOutcomeUnknown", "reloadRequested": True, "verified": False}

    try:
        after = verify(rpc, scope, expected, status(rpc, scope))
    except (ReconnectError, OSError, ValueError):
        return {"status": "reloadUnverified", "reloadRequested": True, "verified": False}
    return {"status": "reconnected" if after["verified"] else "reloadUnverified", "reloadRequested": True, **after}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--thread-id", default=os.environ.get("CODEX_THREAD_ID"), type=uuid.UUID)
    parser.add_argument("--socket", type=Path, default=default_socket(), help="Codex App Server control socket")
    parser.add_argument("--reload-host-mcp", action="store_true", help="Allow Codex to reload MCP for all loaded chats on this App Server")
    args = parser.parse_args()
    if args.thread_id is None or not args.socket.is_absolute():
        parser.error("pass --thread-id (or CODEX_THREAD_ID) and an absolute socket path")

    try:
        verify_socket(args.socket)
        schemas = expected_schemas(MIMIC_HELPER)
        with host_connection(args.socket) as rpc:
            rpc.request("initialize", {"clientInfo": {"name": "mimic-reconnect", "version": "1"}})
            rpc.send("initialized")
            result = reconnect(rpc, str(args.thread_id), schemas, args.reload_host_mcp)
    except ReconnectError as error:
        result = {"status": str(error), "reloadRequested": False, "verified": False}
    except (OSError, ValueError):
        result = {"status": "connectionUnavailable", "reloadRequested": False, "verified": False}
    print(json.dumps(result, sort_keys=True))
    return 0 if result["verified"] else 2


if __name__ == "__main__":
    raise SystemExit(main())
