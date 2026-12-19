"""Merge Nix-managed Kilo defaults into a writable user kilo.jsonc file."""

import json
import os
import re
import sys
import tempfile
from pathlib import Path

_COMMENT_RE = re.compile(r'"(?:\\.|[^"\\])*"|//[^\n]*|/\*[\s\S]*?\*/')
_TRAILING_COMMA_RE = re.compile(r'"(?:\\.|[^"\\])*"|,\s*([}\]])')


def strip_jsonc(text: str) -> str:
    """Remove JSONC comments and trailing commas outside string literals."""
    without_comments = _COMMENT_RE.sub(
        lambda match: match.group(0) if match.group(0).startswith('"') else "",
        text,
    )
    return _TRAILING_COMMA_RE.sub(
        lambda match: (
            match.group(0) if match.group(0).startswith('"') else match.group(1)
        ),
        without_comments,
    )


def merge_config(existing: dict, managed: dict) -> dict:
    """Merge managed Kilo settings into existing user configuration."""
    if not isinstance(existing, dict):
        raise ValueError("existing Kilo config must be a JSON object")
    if not isinstance(managed, dict):
        raise ValueError("managed Kilo config must be a JSON object")

    merged = dict(existing)

    for key in ("$schema", "disabled_providers", "permission"):
        if key in managed and key not in merged:
            merged[key] = managed[key]

    existing_plugins = existing.get("plugin")
    if existing_plugins is None:
        plugins: list = []
    elif not isinstance(existing_plugins, list):
        raise ValueError("existing Kilo config 'plugin' must be a list")
    else:
        plugins = list(existing_plugins)

    for plugin in managed.get("plugin", []):
        if plugin not in plugins:
            plugins.append(plugin)
    if plugins or "plugin" in managed or "plugin" in existing:
        merged["plugin"] = plugins

    existing_providers = existing.get("provider")
    if existing_providers is None:
        providers: dict = {}
    elif not isinstance(existing_providers, dict):
        raise ValueError("existing Kilo config 'provider' must be an object")
    else:
        providers = dict(existing_providers)

    for provider_id, managed_provider in managed.get("provider", {}).items():
        current = providers.get(provider_id)
        if current is None:
            providers[provider_id] = dict(managed_provider)
            continue
        if not isinstance(current, dict):
            raise ValueError(f"existing provider '{provider_id}' must be an object")

        merged_provider = dict(current)
        for field, value in managed_provider.items():
            if field == "options":
                current_options = current.get("options")
                if current_options is None:
                    merged_provider["options"] = dict(value)
                elif not isinstance(current_options, dict):
                    raise ValueError(
                        f"existing provider '{provider_id}.options' must be an object"
                    )
                else:
                    merged_options = dict(current_options)
                    merged_options.update(value)
                    merged_provider["options"] = merged_options
            else:
                merged_provider[field] = value
        providers[provider_id] = merged_provider

    if providers or "provider" in managed or "provider" in existing:
        merged["provider"] = providers

    return merged


def sync_config(target: Path, managed_path: Path) -> None:
    """Merge managed JSON config into target path and replace atomically."""
    managed = json.loads(managed_path.read_text(encoding="utf-8"))
    if target.exists():
        existing = json.loads(strip_jsonc(target.read_text(encoding="utf-8")))
    else:
        existing = {}

    merged = merge_config(existing, managed)

    target.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{target.name}.", dir=target.parent)
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            os.fchmod(handle.fileno(), 0o600)
            json.dump(merged, handle, indent=2)
            handle.write("\n")
        os.replace(tmp_path, target)
    except Exception:
        tmp_path.unlink(missing_ok=True)
        raise


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    if len(args) != 2:
        raise SystemExit("Usage: merge-config.py <target-kilo.jsonc> <managed-json>")
    sync_config(Path(args[0]), Path(args[1]))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
