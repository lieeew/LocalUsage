#!/usr/bin/env python3
"""Sync compact model pricing snapshot from LiteLLM + models.dev.

Zero third-party dependencies (Python 3 stdlib only).
Usage:
    python3 scripts/sync-pricing.py
    python3 scripts/sync-pricing.py --dry-run
    python3 scripts/sync-pricing.py --output path/to/pricing_litellm_snapshot.json
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import math
import os
import sys
import tempfile
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

LITELLM_URL = "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json"
MODELS_DEV_URL = "https://models.dev/api.json"
DEFAULT_OUTPUT = Path(__file__).resolve().parent.parent / "Sources/LocalUsageCore/Resources/pricing_litellm_snapshot.json"
MIN_MODELS = 500
ANCHOR_GROUPS = [
    ("claude-sonnet-4-5", "claude-opus-4-5", "claude-3-7-sonnet-20250219"),
    ("gpt-4o", "gpt-4.1", "gpt-5"),
    ("gemini-2.5-pro", "gemini/gemini-2.5-pro", "gemini-2.5-flash"),
]


def fetch_json(url: str, timeout: int = 30) -> Any:
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": "LocalUsage-PricingSync/1.0 (+https://github.com/lieeew/LocalUsage)",
            "Accept": "application/json",
        },
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        raw = resp.read()
    return json.loads(raw.decode("utf-8"))


def to_float(value: Any) -> float | None:
    if isinstance(value, bool) or value is None:
        return None
    if isinstance(value, (int, float)):
        f = float(value)
        return f if math.isfinite(f) else None
    if isinstance(value, str):
        try:
            f = float(value)
            return f if math.isfinite(f) else None
        except ValueError:
            return None
    return None


def clean_rate(value: float) -> float:
    return round(value, 6)


def parse_litellm(root: dict[str, Any]) -> dict[str, dict[str, float]]:
    models: dict[str, dict[str, float]] = {}
    for key, val in root.items():
        if key == "sample_spec" or not isinstance(val, dict):
            continue
        raw_in = to_float(val.get("input_cost_per_token"))
        raw_out = to_float(val.get("output_cost_per_token"))
        if raw_in is None or raw_out is None or raw_in < 0 or raw_out < 0:
            continue

        i = clean_rate(raw_in * 1_000_000.0)
        o = clean_rate(raw_out * 1_000_000.0)
        raw_cw = to_float(val.get("cache_creation_input_token_cost"))
        cw = clean_rate(raw_cw * 1_000_000.0) if (raw_cw is not None and raw_cw >= 0) else i
        raw_cr = to_float(val.get("cache_read_input_token_cost"))
        cr = clean_rate(raw_cr * 1_000_000.0) if (raw_cr is not None and raw_cr >= 0) else clean_rate(i * 0.1)

        entry: dict[str, float] = {"i": i, "o": o, "cw": cw, "cr": cr}

        for src_field, dst_field in (
            ("input_cost_per_token_above_200k_tokens", "ia"),
            ("output_cost_per_token_above_200k_tokens", "oa"),
            ("cache_creation_input_token_cost_above_200k_tokens", "cwa"),
            ("cache_read_input_token_cost_above_200k_tokens", "cra"),
        ):
            v = to_float(val.get(src_field))
            if v is not None and v >= 0:
                entry[dst_field] = clean_rate(v * 1_000_000.0)

        prio_in = to_float(val.get("input_cost_per_token_priority"))
        if prio_in is not None and raw_in > 0:
            ratio = clean_rate(prio_in / raw_in)
            if ratio > 1.05:
                entry["fast"] = ratio

        models[key] = entry
    return models


FIRST_PARTY_PROVIDERS = [
    "anthropic",
    "openai",
    "google",
    "google-vertex",
    "xai",
    "deepseek",
    "mistral",
    "moonshotai",
    "zai",
    "zhipuai",
    "cohere",
    "alibaba",
    "minimax",
    "amazon-bedrock",
    "azure",
]
FIRST_PARTY_SET = set(FIRST_PARTY_PROVIDERS)


def should_insert_models_dev(existing: dict[str, float] | None, candidate: dict[str, float]) -> bool:
    if existing is None:
        return True
    return existing.get("i", 0) == 0 and existing.get("o", 0) == 0 and (candidate["i"] > 0 or candidate["o"] > 0)


def merge_models_dev(models: dict[str, dict[str, float]], root: dict[str, Any]) -> int:
    added = 0
    ordered_providers = [p for p in FIRST_PARTY_PROVIDERS if p in root] + sorted(
        p for p in root.keys() if p not in FIRST_PARTY_SET
    )
    for provider_id in ordered_providers:
        provider_obj = root.get(provider_id)
        if not isinstance(provider_obj, dict):
            continue
        provider_models = provider_obj.get("models")
        if not isinstance(provider_models, dict):
            continue
        is_first_party = provider_id in FIRST_PARTY_SET
        for model_id in sorted(provider_models.keys()):
            model_obj = provider_models[model_id]
            if not isinstance(model_obj, dict):
                continue
            cost = model_obj.get("cost")
            if not isinstance(cost, dict):
                continue
            raw_in = to_float(cost.get("input"))
            raw_out = to_float(cost.get("output"))
            if raw_in is None or raw_out is None or raw_in < 0 or raw_out < 0:
                continue
            if raw_in == 0 and raw_out == 0:
                continue

            i = clean_rate(raw_in)
            o = clean_rate(raw_out)
            raw_cw = to_float(cost.get("cache_write"))
            cw = clean_rate(raw_cw) if (raw_cw is not None and raw_cw >= 0) else i
            raw_cr = to_float(cost.get("cache_read"))
            cr = clean_rate(raw_cr) if (raw_cr is not None and raw_cr >= 0) else clean_rate(i * 0.1)

            entry: dict[str, float] = {"i": i, "o": o, "cw": cw, "cr": cr}

            over_200k = cost.get("context_over_200k")
            if isinstance(over_200k, dict):
                for src_field, dst_field in (
                    ("input", "ia"),
                    ("output", "oa"),
                    ("cache_write", "cwa"),
                    ("cache_read", "cra"),
                ):
                    v = to_float(over_200k.get(src_field))
                    if v is not None and v >= 0:
                        entry[dst_field] = clean_rate(v)

            if is_first_party:
                composite = model_id if "/" in model_id else f"{provider_id}/{model_id}"
                if should_insert_models_dev(models.get(composite), entry):
                    models[composite] = dict(entry)
                    added += 1

            bare = model_id.rsplit("/", 1)[-1]
            if should_insert_models_dev(models.get(bare), entry):
                models[bare] = dict(entry)
                added += 1

    return added


def validate_models(models: dict[str, dict[str, float]]) -> None:
    if len(models) < MIN_MODELS:
        raise RuntimeError(f"Expected at least {MIN_MODELS} models, got {len(models)}")
    for group in ANCHOR_GROUPS:
        ok = any(
            k in models and models[k].get("i", 0) > 0 and models[k].get("o", 0) > 0
            for k in group
        )
        if not ok:
            raise RuntimeError(f"Anchor pricing validation failed for group: {group}")


def main() -> int:
    parser = argparse.ArgumentParser(description="Sync LocalUsage compact pricing snapshot.")
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT, help="Output JSON path")
    parser.add_argument("--dry-run", action="store_true", help="Fetch and validate without writing output")
    parser.add_argument("--force", action="store_true", help="Write even if models dictionary is unchanged")
    args = parser.parse_args()

    sources: list[str] = []
    models: dict[str, dict[str, float]] = {}

    try:
        litellm_raw = fetch_json(LITELLM_URL)
        if isinstance(litellm_raw, dict):
            models = parse_litellm(litellm_raw)
            if models:
                sources.append("LiteLLM")
                print(f"[LiteLLM] parsed {len(models)} models")
    except (urllib.error.URLError, TimeoutError, ValueError) as exc:
        print(f"[LiteLLM] warning: fetch failed: {exc}", file=sys.stderr)

    try:
        models_dev_raw = fetch_json(MODELS_DEV_URL)
        if isinstance(models_dev_raw, dict):
            added = merge_models_dev(models, models_dev_raw)
            if added > 0:
                sources.append("models.dev")
                print(f"[models.dev] supplemented {added} keys (total {len(models)})")
    except (urllib.error.URLError, TimeoutError, ValueError) as exc:
        print(f"[models.dev] warning: fetch failed: {exc}", file=sys.stderr)

    validate_models(models)

    sorted_models = {k: models[k] for k in sorted(models.keys())}

    if not args.force and args.output.exists():
        try:
            existing = json.loads(args.output.read_text(encoding="utf-8"))
            if existing.get("models") == sorted_models and existing.get("sources") == sources:
                print("No pricing changes detected; skipping write.")
                return 0
        except Exception:
            pass

    payload = {
        "updated_at": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "sources": sources,
        "models": sorted_models,
    }
    serialized = json.dumps(payload, separators=(",", ":"), sort_keys=True, ensure_ascii=False)

    if args.dry_run:
        print(f"[dry-run] validated {len(sorted_models)} models from {sources} ({len(serialized)} bytes)")
        return 0

    args.output.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(dir=str(args.output.parent), prefix=".pricing_tmp_")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(serialized)
        os.replace(tmp_path, args.output)
    finally:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)

    print(f"Wrote {len(sorted_models)} models ({len(serialized)} bytes) to {args.output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
