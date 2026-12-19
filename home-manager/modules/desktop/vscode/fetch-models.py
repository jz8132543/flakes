#!/usr/bin/env python3
import json
import os
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path


def fetch_model_ids(url: str, credential_path: Path) -> list[str]:
    api_key = credential_path.read_text(encoding="utf-8").strip()
    if not api_key:
        raise ValueError("Magpie API credential is empty")

    request = urllib.request.Request(
        url,
        headers={"Authorization": f"Bearer {api_key}", "Accept": "application/json"},
    )
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            payload = json.load(response)
    except urllib.error.HTTPError as error:
        raise RuntimeError(f"Magpie model request failed with HTTP {error.code}") from None

    entries = payload.get("data") if isinstance(payload, dict) else None
    if not isinstance(entries, list):
        raise ValueError("Magpie returned an invalid model catalog")

    model_ids = sorted(
        {
            entry["id"]
            for entry in entries
            if isinstance(entry, dict)
            and isinstance(entry.get("id"), str)
            and entry["id"].strip()
            and not any(ord(char) < 32 for char in entry["id"])
        }
    )
    if not model_ids:
        raise ValueError("Magpie returned no usable models")
    return model_ids


def write_catalog(path: Path, model_ids: list[str]) -> None:
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    descriptor, temporary_path = tempfile.mkstemp(prefix=".magpie-models.", dir=path.parent)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as output:
            json.dump({"models": model_ids, "updatedAt": int(time.time())}, output)
            output.write("\n")
            output.flush()
            os.fsync(output.fileno())
        os.chmod(temporary_path, 0o600)
        os.replace(temporary_path, path)
    except BaseException:
        try:
            os.unlink(temporary_path)
        except FileNotFoundError:
            pass
        raise


def main() -> None:
    credentials_directory = Path(os.environ["CREDENTIALS_DIRECTORY"])
    catalog_path = Path(os.environ["KILO_MODEL_CATALOG"])
    url = os.environ.get("MAGPIE_MODELS_URL", "https://api.dora.im/v1/models")
    model_ids = fetch_model_ids(url, credentials_directory / "api-key")
    write_catalog(catalog_path, model_ids)
    print(f"Updated Kilo model catalog with {len(model_ids)} models")


if __name__ == "__main__":
    main()
