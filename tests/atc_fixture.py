"""Evaluate the retired ATS roles without enrolling a real edge or changing DNS."""

import json
from pathlib import Path
import shlex
import subprocess


ROOT = Path(__file__).resolve().parents[1]


def run(*args, text=None):
    result = subprocess.run(args, input=text, text=True, capture_output=True, cwd=ROOT)
    if result.returncode:
        raise RuntimeError(f"{shlex.join(map(str, args))}:\n{result.stderr}{result.stdout}")
    return result.stdout


def evaluate(attribute, apply="x: x", host="fra0"):
    # Use paths from the same flake snapshot, also when a Pingap role is prepared.
    modules = ("s.atc.all ++ [ { disabledModules = [ s.pingap.control ]; } ]" if host == "fra0" else
               "[ s.atc.edge { disabledModules = [ s.pingap.service ]; services.atc.edge.enable = true; } ]")
    select = f"""h: let
      s = h._module.specialArgs.nixosModules.services;
      c = (h.extendModules {{ modules = {modules}; }}).config;
    in ({apply}) c.{attribute}"""
    return json.loads(run("nix", "eval", "--no-update-lock-file", "--json",
                          f"path:.#nixosConfigurations.{host}", "--apply", select))


def generated_text(attribute, name, host="fra0"):
    context = evaluate(attribute, "s: builtins.attrNames (builtins.getContext (toString s))", host)
    paths = [p for p in context if p.endswith(f"-{name}.drv")]
    assert len(paths) == 1, (name, context)
    derivations = json.loads(run("nix", "derivation", "show", paths[0]))
    drv = next(iter(derivations.get("derivations", derivations).values()))
    return drv.get("structuredAttrs", {}).get("text") or drv["env"]["text"]
