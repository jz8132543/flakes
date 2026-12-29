#!/usr/bin/env python3
"""Inventory SOPS references and create new encrypted project secret files."""

from __future__ import annotations

import argparse
import base64
import json
import os
import re
import secrets
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

ROOT = (
    Path(os.environ["PROJECT_SECRETS_ROOT"])
    if "PROJECT_SECRETS_ROOT" in os.environ
    else Path(__file__).resolve().parents[3]
).resolve()
KEY_PART = re.compile(r"^[A-Za-z0-9_.@+-]+$")
SOPS_REF = re.compile(r'sops\.placeholder\."([^"$]+)"|sops\.secrets\."([^"$]+)"')
PRESERVE = {"ssh/id_ed25519", "xray/private_key", "xray/public_key", "xray/uuid", "xray/short_id", "matrix/signing-key"}
EXTERNAL = ("api_key", "api-key", "api_token", "cloudflare", "github-token", "openai", "openrouter", "telegram", "session", "repository", "access_key")


def key_parts(key: str) -> tuple[str, ...]:
    result = tuple(key.split("/"))
    if not result or any(part in {".", ".."} or not KEY_PART.fullmatch(part) for part in result):
        raise ValueError("key must be slash-separated simple YAML names")
    return result


def sops_index(parts: tuple[str, ...]) -> str:
    return "".join(f"[{json.dumps(part)}]" for part in parts)


def get_path(document: object, parts: tuple[str, ...]) -> tuple[bool, object | None]:
    value = document
    for part in parts:
        if not isinstance(value, dict) or part not in value:
            return False, None
        value = value[part]
    return True, value


def put_path(document: dict, parts: tuple[str, ...], value: str) -> None:
    current = document
    for part in parts[:-1]:
        child = current.setdefault(part, {})
        if not isinstance(child, dict):
            raise ValueError(f"secret path conflicts with scalar field {part}")
        current = child
    current[parts[-1]] = value


def run_sops(args: list[str]) -> str:
    try:
        result = subprocess.run(["sops", *args], cwd=ROOT, text=True, capture_output=True, check=False)
    except FileNotFoundError as exc:
        raise RuntimeError("sops is required; run inside the project devshell") from exc
    if result.returncode:
        lines = result.stderr.strip().splitlines()
        raise RuntimeError(lines[-1] if lines else "SOPS command failed")
    return result.stdout


def secret_path(root: Path, relative: str) -> Path:
    rel = Path(relative)
    if rel.is_absolute() or ".." in rel.parts or "secrets" not in rel.parts:
        raise ValueError("target must be a repository-relative YAML under secrets/")
    unresolved = root / rel
    if unresolved.is_symlink():
        raise ValueError("refusing to write through a symlink")
    path = unresolved.resolve()
    if root.resolve() not in path.parents or path.suffix not in {".yaml", ".yml"}:
        raise ValueError("target must be a YAML file inside the repository")
    return path


def decrypt(path: Path) -> dict:
    try:
        value = json.loads(run_sops(["--decrypt", "--output-type", "json", str(path)]))
    except json.JSONDecodeError as exc:
        raise RuntimeError("SOPS document must contain a JSON-compatible mapping") from exc
    if not isinstance(value, dict):
        raise RuntimeError("SOPS document root must be a mapping")
    return value


def create_encrypted_file(
    root: Path, relative: str, values: dict[str, str], age_recipient: str | None = None
) -> Path:
    """Create a new SOPS file; never edit or rotate an existing document."""
    path = secret_path(root, relative)
    if path.exists():
        raise ValueError("refusing to modify an existing SOPS file; choose a new namespace file")
    parsed = {key_parts(key): value for key, value in values.items()}
    if not parsed or any(not isinstance(value, str) or not value for value in parsed.values()):
        raise ValueError("one or more non-empty secret values are required")
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="project-secrets-") as temp_name:
        temp = Path(temp_name)
        os.chmod(temp, 0o700)
        document: dict = {}
        for parts, value in parsed.items():
            put_path(document, parts, value)
        plain = temp / "plain.json"
        plain.write_text(json.dumps(document, ensure_ascii=True), encoding="utf-8")
        os.chmod(plain, 0o600)
        fd, stage_name = tempfile.mkstemp(prefix=".sops-new-", suffix=path.suffix, dir=path.parent)
        os.close(fd)
        staged = Path(stage_name)
        try:
            encrypt_args = [
                "--encrypt", "--input-type", "json", "--output-type", "yaml",
                "--filename-override", str(path.relative_to(root)), "--output", str(staged), str(plain),
            ]
            if age_recipient is not None:
                if not re.fullmatch(r"age1[0-9a-z]{58}", age_recipient):
                    raise ValueError("recipient must be an age X25519 public key")
                encrypt_args[1:1] = ["--age", age_recipient]
            run_sops(encrypt_args)
            os.chmod(staged, 0o600)
            if age_recipient is None:
                check = decrypt(staged)
                for parts, expected in parsed.items():
                    found, actual = get_path(check, parts)
                    if not found or actual != expected:
                        raise RuntimeError("SOPS round-trip verification failed")
            try:
                os.link(staged, path)
            except FileExistsError as exc:
                raise ValueError("target appeared during generation; refusing to overwrite it") from exc
        finally:
            staged.unlink(missing_ok=True)
    return path


def generated_value(kind: str, size: int) -> str:
    if kind == "xray-short-id":
        if not 1 <= size <= 8:
            raise ValueError("Xray Reality short IDs must be 1 to 8 bytes")
        return secrets.token_hex(size)
    if not 16 <= size <= 4096:
        raise ValueError("random byte count must be 16 to 4096")
    if kind == "token":
        return secrets.token_urlsafe(size)
    if kind == "hex":
        return secrets.token_hex(size)
    if kind == "base64":
        return base64.urlsafe_b64encode(secrets.token_bytes(size)).decode("ascii").rstrip("=")
    if kind == "uuid":
        return str(uuid.uuid4())
    raise ValueError("unsupported generation kind")


def classify(key: str) -> str:
    lower = key.lower()
    if key in PRESERVE or any(tag in lower for tag in ("private_key", "server_private", "signing-key")):
        return "preserve existing identity; do not rotate generically"
    if any(tag in lower for tag in EXTERNAL):
        return "provider/existing credential; import securely, do not fabricate"
    if any(tag in lower for tag in ("passwd", "secret", "token", "uuid", "short_id")):
        return "generate only for a new consumer; preserve existing values"
    return "service-specific; inspect consumer requirements first"


def catalog(root: Path) -> int:
    references: dict[str, set[str]] = {}
    for folder in ("nixos", "home-manager", "scripts", "terraform"):
        base = root / folder
        if not base.exists():
            continue
        for source in base.rglob("*"):
            if not source.is_file() or source.suffix not in {".nix", ".py", ".sh", ".tf", ".json"}:
                continue
            try:
                text = source.read_text(encoding="utf-8")
            except (OSError, UnicodeDecodeError):
                continue
            for match in SOPS_REF.finditer(text):
                key = match.group(1) or match.group(2)
                references.setdefault(key, set()).add(str(source.relative_to(root)))
    print("SOPS key names and source paths only; no values are decrypted:")
    for key in sorted(references):
        print(f"{key}\t{classify(key)}\t{', '.join(sorted(references[key]))}")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("catalog", help="list referenced keys and conservative handling guidance")
    generate = commands.add_parser("generate", help="create a new namespace and generated value")
    generate.add_argument("file")
    generate.add_argument("key")
    generate.add_argument("kind", choices=("token", "hex", "base64", "uuid", "xray-short-id"))
    generate.add_argument("--bytes", type=int, default=32)
    imported = commands.add_parser("import", help="create a new namespace from a protected local value file")
    imported.add_argument("file")
    imported.add_argument("key")
    imported.add_argument("value_file", type=Path)
    args = parser.parse_args(argv)
    try:
        if args.command == "catalog":
            return catalog(ROOT)
        if args.command == "generate":
            value = generated_value(args.kind, args.bytes)
        else:
            if args.value_file.is_symlink() or not args.value_file.is_file():
                raise ValueError("value input must be a regular non-symlink file")
            value = args.value_file.read_text(encoding="utf-8")
            if not value:
                raise ValueError("value input file is empty")
        output = create_encrypted_file(ROOT, args.file, {args.key: value})
        print(f"Created encrypted namespace {output.relative_to(ROOT)}")
        return 0
    except (OSError, RuntimeError, ValueError) as exc:
        print(f"project-secrets: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
