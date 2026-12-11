#!/usr/bin/env python3
"""Review exported variables and write a secret-free tfvars template."""

import argparse
import re
from pathlib import Path

VARIABLE = re.compile(r'^variable\s+"([A-Za-z_][A-Za-z0-9_-]*)"\s*\{')
DEFAULT = re.compile(r"^\s{2}default\s*=")
ASSIGNMENT = re.compile(r"^[ \t]*([A-Za-z_][A-Za-z0-9_-]*)[ \t]*=")


def variables(path: Path) -> dict[str, bool]:
    """Return active variable names and whether each has a default."""
    if not path.exists():
        return {}
    result: dict[str, bool] = {}
    current = None
    for line in path.read_text().splitlines():
        if current is None:
            if match := VARIABLE.match(line):
                current = match.group(1)
                result[current] = False
        elif line.startswith("}"):
            current = None
        elif DEFAULT.match(line):
            result[current] = True
    return result


def assignments(path: Path) -> set[str]:
    if not path.exists():
        return set()
    return {
        match.group(1)
        for line in path.read_text().splitlines()
        if (match := ASSIGNMENT.match(line))
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--base-file", type=Path, required=True)
    parser.add_argument("--head-file", type=Path, required=True)
    parser.add_argument("--template-file", type=Path, required=True)
    parser.add_argument("--summary-file", type=Path, required=True)
    parser.add_argument("--tfvars-file", type=Path, help="Decoded target environment tfvars")
    args = parser.parse_args()

    current = variables(args.head_file)
    new = sorted(set(current) - set(variables(args.base_file)))
    required = {name for name, optional in current.items() if not optional}
    supplied = assignments(args.tfvars_file) if args.tfvars_file else required
    missing = sorted(required - supplied)

    for name in new:
        print(f"::warning title=New exported Terraform variable::{name} requires a GitHub environment value")
    if missing:
        print(f"::error title=Missing exported Terraform values::{', '.join(missing)}")

    with args.summary_file.open("a") as summary:
        summary.write("### Exported Terraform variable review\n\n")
        if new:
            summary.write("⚠️ New exported variables detected:\n\n")
            summary.writelines(f"- `{name}`\n" for name in new)
        elif not missing:
            summary.write("No new exported variables detected.\n")
        if missing:
            summary.write("\n❌ The target GitHub environment is missing values for:\n\n")
            summary.writelines(f"- `{name}`\n" for name in missing)
        elif args.tfvars_file:
            summary.write("\nThe target environment supplies every required exported variable.\n")
        if not new and not missing:
            return

        template = "".join(f'{name} = "REPLACE_ME"\n' for name in sorted(current))
        args.template_file.write_text(template)
        summary.write(
            "\nCopy this secret-free template to a local file, replace every placeholder, "
            "and upload separately for each target environment:\n\n```hcl\n"
        )
        summary.write(template)
        summary.write(
            "```\n\n```sh\n"
            "./scripts/push_env_secrets.sh --env qa --file qa.auto.tfvars\n"
            "./scripts/push_env_secrets.sh --env prod --file prod.auto.tfvars\n"
            "```\n\nNever commit the completed files. Secret-valued Terraform variables "
            "should also be marked `sensitive = true`.\n"
        )

    if missing:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
