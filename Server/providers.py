"""Managed OpenAI-compatible providers. No credentials in public responses."""

from __future__ import annotations

import hashlib
import http.client
import ipaddress
import json
import os
import re
import socket
import tempfile
import threading
import time
import uuid
from pathlib import Path

from direct_relay import MODEL_ID_PATTERN, RelayError, _check_status, direct_endpoint

EFFORTS = {
    "compatible": ("none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"),
    "deepseek": ("off", "low", "high", "max"),
}
ID_PATTERN = re.compile(r"[0-9a-f]{32}")
ROUTE_PREFIX = "managed:"
EFFORT_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,31}")


def valid_effort(value):
    return isinstance(value, str) and value != "default" and EFFORT_ID.fullmatch(value) is not None


def advertised_efforts(item):
    containers = [item]
    for key in ("capabilities", "reasoning", "effort", "metadata"):
        value = item.get(key)
        if isinstance(value, dict):
            containers.append(value)
            if isinstance(value.get("reasoning"), dict):
                containers.append(value["reasoning"])
    for container in containers:
        for key in ("supported_reasoning_efforts", "reasoning_efforts", "supported_levels",
                    "reasoning_effort_levels", "effort_levels", "levels", "reasoningEfforts"):
            value = container.get(key)
            if isinstance(value, list):
                levels = [entry.get("effort", entry.get("id", entry.get("value")))
                          if isinstance(entry, dict) else entry for entry in value]
                return list(dict.fromkeys(level for level in levels if valid_effort(level)))[:32]
    return None


def reasoning_parameters(protocol, effort):
    if effort == "default":
        return {}
    if not valid_effort(effort):
        raise ValueError("Unsupported reasoning effort")
    if protocol == "deepseek":
        if effort == "off":
            return {"thinking": {"type": "disabled"}}
        return {"thinking": {"type": "enabled"}, "reasoning_effort": effort}
    return {"reasoning_effort": effort}


def public_addresses(host, port):
    addresses = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM, proto=socket.IPPROTO_TCP)
    if not addresses:
        raise ValueError("No upstream address")
    for _, _, _, _, address in addresses:
        ip = ipaddress.ip_address(address[0])
        ip = getattr(ip, "ipv4_mapped", None) or ip
        if (not ip.is_global or ip.is_multicast or ip.is_reserved or
                (ip.version == 6 and (ip in ipaddress.ip_network("64:ff9b::/96") or
                                     ip in ipaddress.ip_network("2002::/16") or
                                     ip in ipaddress.ip_network("2001::/32")))):
            raise ValueError("Provider must resolve only to public Internet addresses")
    return addresses


class PublicHTTPSConnection(http.client.HTTPSConnection):
    """Connect to a validated DNS result without a second lookup; retain TLS hostname verification."""

    def __init__(self, host, port=None, *, timeout):
        super().__init__(host, port, timeout=timeout)
        self._create_connection = self._connect_public

    @staticmethod
    def _connect_public(address, timeout, source_address=None):
        last_error = OSError("No upstream address")
        deadline = time.monotonic() + timeout
        for family, kind, proto, _, endpoint in public_addresses(*address):
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("Provider connection timed out")
            sock = socket.socket(family, kind, proto)
            try:
                sock.settimeout(remaining)
                sock.connect(endpoint)
                return sock
            except OSError as error:
                last_error = error
                sock.close()
        raise last_error


def _text(value, limit):
    if not isinstance(value, str) or not value.strip() or not value.isprintable() or len(value) > limit:
        raise ValueError("Invalid provider name")
    return value.strip()


def _settings(body, previous=None):
    url = body.get("url")
    if not isinstance(url, str) or len(url) > 512:
        raise ValueError("Enter an HTTPS API base URL")
    url = url.rstrip("/")
    if url.endswith("/chat/completions"):
        url = url[:-len("/chat/completions")]
    endpoint = direct_endpoint(url + "/chat/completions")
    if endpoint.port not in (None, 443) or "%" in endpoint.netloc:
        raise ValueError("Use a public HTTPS endpoint on port 443")
    protocol = body.get("protocol", "compatible")
    if not isinstance(protocol, str) or protocol not in EFFORTS:
        raise ValueError("Invalid provider protocol")
    # Never forward a saved key to a different base URL without explicit re-entry.
    key = body.get("api_key")
    if key is None and previous and url == previous["url"]:
        key = previous["api_key"]
    if not isinstance(key, str) or not 1 <= len(key) <= 1024 or not all(33 <= ord(c) <= 126 for c in key):
        raise ValueError("Enter an API key (required again when changing the upstream URL)")
    return {"url": url, "protocol": protocol, "api_key": key}


def _model(body, protocol):
    if not isinstance(body, dict):
        raise ValueError("Invalid model")
    model = body.get("id")
    if not isinstance(model, str) or not MODEL_ID_PATTERN.fullmatch(model):
        raise ValueError("Invalid upstream model ID")
    efforts = body.get("efforts", [])
    if (not isinstance(efforts, list) or len(efforts) > 32 or
            any(not valid_effort(level) for level in efforts) or
            len(set(efforts)) != len(efforts)):
        raise ValueError("Invalid reasoning levels for this protocol")
    vision = body.get("vision", False)
    if not isinstance(vision, bool):
        raise ValueError("Invalid vision capability")
    return {"id": model, "name": _text(body.get("name") or model, 128), "efforts": efforts, "vision": vision}


class ProviderStore:
    def __init__(self, directory: Path):
        self.path = directory / "providers.json"
        self.lock = threading.RLock()
        self.providers = {}
        if self.path.exists():
            os.chmod(self.path, 0o600)
            self.providers = json.loads(self.path.read_text(encoding="utf-8"))

    @staticmethod
    def _public(provider):
        return {key: value for key, value in provider.items() if key != "api_key"}

    def list(self):
        with self.lock:
            return [self._public(provider) for provider in self.providers.values()]

    def sources(self):
        with self.lock:
            return list(self.providers.values())

    def _previous(self, identity):
        if identity is None:
            return None
        if not isinstance(identity, str) or not ID_PATTERN.fullmatch(identity) or identity not in self.providers:
            raise ValueError("Provider not found")
        return self.providers[identity]

    def _commit(self, updated):
        fd, filename = tempfile.mkstemp(prefix=".providers-", dir=self.path.parent)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as output:
                json.dump(updated, output, ensure_ascii=False)
                output.flush()
                os.fsync(output.fileno())
            os.replace(filename, self.path)
            self.providers = updated
        finally:
            if os.path.exists(filename):
                os.unlink(filename)

    def save(self, body):
        with self.lock:
            previous = self._previous(body.get("id"))
            if previous is None and len(self.providers) >= 12:
                raise ValueError("Provider limit reached")
            settings = _settings(body, previous)
            raw_models = body.get("models")
            if not isinstance(raw_models, list) or not 1 <= len(raw_models) <= 32:
                raise ValueError("Configure 1–32 models")
            models = [_model(model, settings["protocol"]) for model in raw_models]
            if len({model["id"] for model in models}) != len(models):
                raise ValueError("Duplicate model ID")
            identity = previous["id"] if previous else uuid.uuid4().hex
            provider = {**settings, "id": identity, "name": _text(body.get("name"), 64), "models": models}
            self._commit({**self.providers, identity: provider})
            return self._public(provider)

    def delete(self, identity):
        with self.lock:
            if self._previous(identity) is None:
                raise ValueError("Provider not found")
            self._commit({key: value for key, value in self.providers.items() if key != identity})

    @staticmethod
    def _route(provider, model):
        # Endpoint changes create a new route; old conversations are not replayed to a new origin.
        material = "\0".join((provider["url"], provider["protocol"], model["id"])).encode()
        return ROUTE_PREFIX + provider["id"] + ":" + hashlib.sha256(material).hexdigest()[:32]

    def catalog(self, live_models=None):
        live_models = live_models or (lambda provider: provider["models"])
        with self.lock:
            return [{"id": self._route(provider, model), "name": model["name"], "provider": provider["name"],
                     "efforts": model["efforts"], "vision": model["vision"]}
                    for provider in self.providers.values() for model in live_models(provider)]

    def resolve(self, route, live_models=None):
        live_models = live_models or (lambda provider: provider["models"])
        with self.lock:
            parts = route.split(":")
            provider = self.providers.get(parts[1]) if len(parts) == 3 else None
            if provider:
                for model in live_models(provider):
                    if self._route(provider, model) == route:
                        return provider, model
        raise RelayError("DIRECT_MODEL_UNAVAILABLE")

    def discover(self, body):
        with self.lock:
            settings = _settings(body, self._previous(body.get("id")))
        return self.fetch_models(settings["url"] + "/models", settings["api_key"], settings["protocol"])

    @staticmethod
    def fetch_models(url, api_key, protocol, *, fixed_endpoint=False, fallback=()):
        endpoint = direct_endpoint(url)
        connection_type = http.client.HTTPSConnection if fixed_endpoint else PublicHTTPSConnection
        connection = connection_type(endpoint.hostname, endpoint.port, timeout=4)
        timer = None
        try:
            connection.connect()
            upstream_socket = connection.sock
            def interrupt():
                try:
                    upstream_socket.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
            timer = threading.Timer(6, interrupt)
            timer.daemon = True
            timer.start()
            connection.request("GET", endpoint.path, headers={"Authorization": "Bearer " + api_key,
                                                              "Accept": "application/json"})
            with connection.getresponse() as response:
                _check_status(response.status)
                raw = response.read(512 * 1024 + 1)
            if len(raw) > 512 * 1024:
                raise ValueError("Model catalog too large")
            payload = json.loads(raw)
            if not isinstance(payload, dict) or not isinstance(payload.get("data"), list):
                raise ValueError("Invalid model catalog")
        finally:
            if timer:
                timer.cancel()
            connection.close()
        previous = {row["id"]: row for row in fallback}
        results = {}
        for item in payload["data"]:
            model_id = item.get("id") if isinstance(item, dict) else None
            if not isinstance(model_id, str) or not MODEL_ID_PATTERN.fullmatch(model_id):
                continue
            prior = previous.get(model_id, {})
            advertised = advertised_efforts(item)
            if protocol == "deepseek" and endpoint.hostname == "api.deepseek.com" and advertised:
                advertised = list(dict.fromkeys(["off", *advertised]))
            efforts = advertised if advertised is not None else prior.get("efforts", [])
            modalities = item.get("input_modalities")
            if isinstance(modalities, list) or isinstance(item.get("supports_vision"), bool):
                vision = item.get("supports_vision") is True or (isinstance(modalities, list) and "image" in modalities)
            else:
                vision = prior.get("vision", False)
            try:
                name = _text(item.get("name"), 128)
            except ValueError:
                name = prior.get("name", model_id)
            results[model_id] = _model({"id": model_id, "name": name, "efforts": efforts, "vision": vision}, protocol)
        if payload["data"] and not results:
            raise ValueError("No valid model IDs in catalog")
        return sorted(results.values(), key=lambda model: model["id"].casefold())[:128]
