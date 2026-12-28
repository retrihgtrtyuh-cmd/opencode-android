#!/usr/bin/env python3
"""Generate the bundled opencode model catalog with RouterAI added.

The Android launcher starts opencode with OPENCODE_MODELS_PATH pointing at
this catalog. Keeping RouterAI in the catalog makes it a regular built-in
OpenAI-compatible provider: it appears in the connect dialog with the normal
API key form and exposes the model list returned by RouterAI.

Usage:
    python3 scripts/generate-routerai-catalog.py \
        --snapshot /path/to/opencode/packages/core/src/models-dev/snapshot.txt

The snapshot is the v2 models.dev snapshot bundled with opencode 2.2.7 (the
runtime shipped in this app). The script fetches the public RouterAI model
list from https://routerai.ru/api/v1/models and writes
app/src/main/assets/models-routerai.catalog (gzip-compressed; the .catalog
name keeps Android's asset packager from unpacking it).
"""

from __future__ import annotations

import argparse
import datetime
import gzip
import json
import urllib.request
from pathlib import Path

ROUTERAI_API = "https://routerai.ru/api/v1/models"
ROUTERAI_BASE_URL = "https://routerai.ru/api/v1"
ROUTERAI_ID = "routerai"
DEFAULT_OUTPUT = Path("app/src/main/assets/models-routerai.catalog")

MODALITIES = {
    "text": ["text"],
    "image": ["image/png", "image/jpeg", "image/webp", "image/gif"],
    "file": ["application/pdf"],
    "audio": ["audio/wav", "audio/mpeg", "audio/ogg", "audio/flac", "audio/mp4"],
    "video": ["video/mp4", "video/webm", "video/quicktime"],
}


def modality_list(values: list[str] | None, output: bool = False) -> list[str]:
    result: list[str] = []
    for value in values or []:
        mapped = MODALITIES.get(value, [value])
        for item in mapped:
            if item not in result:
                result.append(item)
    if output and "text" not in result:
        result.insert(0, "text")
    return result


def release_date(created: object) -> str:
    if isinstance(created, (int, float)) and created > 0:
        try:
            return datetime.datetime.fromtimestamp(created, datetime.timezone.utc).strftime("%Y-%m-%d")
        except (OverflowError, OSError, ValueError):
            pass
    return "2026-01-01"


def build_model(model: dict) -> dict | None:
    model_id = model.get("id")
    if not isinstance(model_id, str) or not model_id:
        return None
    architecture = model.get("architecture") or {}
    output_modalities = architecture.get("output_modalities") or []
    if "text" not in output_modalities:
        return None

    parameters = set(model.get("supported_parameters") or [])
    reasoning = bool(parameters & {"reasoning", "reasoning_effort", "include_reasoning"})
    reasoning_capability: dict = {"supported": reasoning}
    if reasoning:
        reasoning_capability["toggle"] = True
        if "reasoning_effort" in parameters:
            reasoning_capability["effort"] = ["low", "medium", "high"]

    name = model.get("name") or model_id
    if ": " in name:
        name = name.split(": ", 1)[1]

    context = model.get("context_length")
    if not isinstance(context, int) or context <= 0:
        context = 128000

    result = {
        "id": model_id,
        "type": "chat",
        "name": name,
        "release_date": release_date(model.get("created")),
        "modalities": {
            "input": modality_list(architecture.get("input_modalities") or ["text"]),
            "output": ["text"],
        },
        "capabilities": {
            "tools": {"supported": "tools" in parameters},
            "reasoning": reasoning_capability,
            "temperature": "temperature" in parameters,
        },
        "limit": {"context": context},
        "api": {
            "chat-completions": {
                "base_url": ROUTERAI_BASE_URL,
                "sdk": {
                    "aisdk": "@ai-sdk/openai-compatible",
                    "opencodeai": "@opencode/ai/providers/openai-compatible",
                },
                "capabilities": {"tools": {"updates": False}},
            }
        },
    }
    # RouterAI prices are in RUB, while models.dev costs are USD per million
    # tokens; leave cost unset instead of showing a wrong USD amount.
    return result


def fetch_routerai_models(api_url: str) -> list[dict]:
    request = urllib.request.Request(api_url, headers={"User-Agent": "opencode"})
    with urllib.request.urlopen(request, timeout=30) as response:
        payload = json.load(response)
    data = payload.get("data")
    if not isinstance(data, list):
        raise SystemExit("unexpected RouterAI response: missing data list")
    return data


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--snapshot", required=True, type=Path, help="opencode v2 models.dev snapshot.txt")
    parser.add_argument("--api", default=ROUTERAI_API, help="RouterAI models endpoint")
    parser.add_argument("--out", default=DEFAULT_OUTPUT, type=Path, help="output .json.gz asset")
    args = parser.parse_args()

    catalog = json.loads(args.snapshot.read_text(encoding="utf-8"))
    models: dict[str, dict] = {}
    for raw_model in fetch_routerai_models(args.api):
        model = build_model(raw_model)
        if model:
            models[model["id"]] = model

    catalog[ROUTERAI_ID] = {
        "id": ROUTERAI_ID,
        "name": "RouterAI",
        "doc": "https://routerai.ru",
        "env": ["ROUTERAI_API_KEY"],
        "models": dict(sorted(models.items())),
    }

    raw = json.dumps(catalog, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_bytes(gzip.compress(raw, compresslevel=9, mtime=0))
    print(f"wrote {args.out} ({len(models)} RouterAI models, {args.out.stat().st_size} bytes gzip)")


if __name__ == "__main__":
    main()
