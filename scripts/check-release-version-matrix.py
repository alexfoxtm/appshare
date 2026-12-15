#!/usr/bin/env python3
"""Dry-run gate for one AppShare release across every shipped Apple/Android target.

This reads release metadata JSON given on the command line. It never builds,
stages, installs, signs, pushes, tags, or reserves a version, and it never scans
the filesystem for metadata: only the paths passed as arguments are read
(metadata files plus any ``--source-file TARGET=PATH`` files).

Each metadata file may describe the whole release or one fragment of it. Targets
are merged across files; ``platforms`` is the union of the declared shipped set.

Schema::

    {
      "platforms": ["ios", "android"],
      "publicVersion": "3.2.0",              # optional canonical version
      "previousCounters": {"ios": 411},      # optional last shipped counters
      "targets": [
        {
          "platform": "ios",
          "target": "ios-appstore",          # optional label
          "publicVersion": "3.2.0",
          "nativeCounter": 412,
          "commit": "297182d0e6497a31fe78dfa52fa07b6822d949f0",
          "artifactDigest": "sha256:...",
          "expectedArtifactDigest": "sha256:...",
          "signingIdentity": "Apple Distribution: ...",
          "expectedSigningIdentity": "Apple Distribution: ..."
        }
      ]
    }

An optional ``--source-file TARGET=PATH`` names the file a target's public
version comes from (Mac: the ``VERSION`` file in the Mac source checkout;
mobile: ``app.config.ts``). The file content is read as-is -- a plain
``VERSION`` file contributes its first non-empty line, while ``app.config.ts``
(and similar sources) contributes the ``version: "..."`` value -- and a target
fails the gate when its declared ``publicVersion`` differs from what the file
says. Only explicitly passed paths are read; a missing source file is a usage
error, never a silent pass.

The whole release is gated: every declared platform must have a target (no
partial rollout), all targets must share one public version and one commit,
native counters must be distinct and monotonic per platform, digests must match
their expected value and be unique, and each signing identity must match its
expected value. The matrix is always printed, followed by the first failure.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Mapping, Sequence

EXIT_OK = 0
EXIT_GATE_FAILED = 1
EXIT_METADATA_ERROR = 2


class MetadataError(ValueError):
    """The metadata is unreadable or does not have the documented shape."""


@dataclass(frozen=True)
class Target:
    platform: str
    name: str
    public_version: str
    native_counter: int
    commit: str
    artifact_digest: str
    expected_artifact_digest: str
    signing_identity: str
    expected_signing_identity: str

    @property
    def label(self) -> str:
        return f"{self.platform}/{self.name}"


@dataclass(frozen=True)
class Matrix:
    platforms: tuple[str, ...]
    public_version: str | None
    previous_counters: dict[str, int]
    targets: tuple[Target, ...]


@dataclass(frozen=True)
class Report:
    matrix: Matrix
    failures: tuple[str, ...]

    @property
    def ok(self) -> bool:
        return not self.failures


def _text(value: Any, field: str) -> str:
    if not isinstance(value, str) or not value.strip():
        raise MetadataError(f"{field} must be a non-empty string")
    return value


def _counter(value: Any, field: str) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or value <= 0:
        raise MetadataError(f"{field} must be a positive integer")
    return value


def _target(raw: Any, index: int) -> Target:
    if not isinstance(raw, dict):
        raise MetadataError(f"targets[{index}] must be an object")
    field = f"targets[{index}]"
    platform = _text(raw.get("platform"), f"{field}.platform")
    return Target(
        platform=platform,
        name=_text(raw.get("target", platform), f"{field}.target"),
        public_version=_text(raw.get("publicVersion"), f"{field}.publicVersion"),
        native_counter=_counter(raw.get("nativeCounter"), f"{field}.nativeCounter"),
        commit=_text(raw.get("commit"), f"{field}.commit"),
        artifact_digest=_text(raw.get("artifactDigest"), f"{field}.artifactDigest"),
        expected_artifact_digest=_text(
            raw.get("expectedArtifactDigest"), f"{field}.expectedArtifactDigest"
        ),
        signing_identity=_text(raw.get("signingIdentity"), f"{field}.signingIdentity"),
        expected_signing_identity=_text(
            raw.get("expectedSigningIdentity"), f"{field}.expectedSigningIdentity"
        ),
    )


def load_matrix(paths: Sequence[Path]) -> Matrix:
    platforms: list[str] = []
    public_versions: list[str] = []
    previous_counters: dict[str, int] = {}
    targets: list[Target] = []

    for path in paths:
        try:
            raw = json.loads(path.read_text(encoding="utf-8"))
        except OSError as error:
            raise MetadataError(f"{path}: {error}") from error
        except json.JSONDecodeError as error:
            raise MetadataError(f"{path}: invalid JSON: {error}") from error
        if not isinstance(raw, dict):
            raise MetadataError(f"{path}: metadata must be a JSON object")

        declared = raw.get("platforms", [])
        if not isinstance(declared, list):
            raise MetadataError(f"{path}: platforms must be a list")
        for platform in declared:
            platform = _text(platform, f"{path}: platforms[]")
            if platform not in platforms:
                platforms.append(platform)

        if "publicVersion" in raw:
            version = _text(raw["publicVersion"], f"{path}: publicVersion")
            if public_versions and version != public_versions[0]:
                raise MetadataError(
                    f"{path}: publicVersion {version!r} conflicts with {public_versions[0]!r}"
                )
            public_versions.append(version)

        counters = raw.get("previousCounters", {})
        if not isinstance(counters, dict):
            raise MetadataError(f"{path}: previousCounters must be an object")
        for platform, counter in counters.items():
            platform = _text(platform, f"{path}: previousCounters key")
            counter = _counter(counter, f"{path}: previousCounters[{platform!r}]")
            if platform in previous_counters and previous_counters[platform] != counter:
                raise MetadataError(
                    f"{path}: previous counter for {platform!r} conflicts with "
                    f"{previous_counters[platform]}"
                )
            previous_counters[platform] = counter

        raw_targets = raw.get("targets")
        if not isinstance(raw_targets, list) or not raw_targets:
            raise MetadataError(f"{path}: targets must be a non-empty list")
        targets.extend(_target(item, index) for index, item in enumerate(raw_targets))

    if not platforms:
        raise MetadataError("metadata must declare at least one shipped platform in 'platforms'")
    if not targets:
        raise MetadataError("metadata must contain at least one target")
    baseline_platforms = set(previous_counters) - set(platforms)
    if baseline_platforms:
        raise MetadataError(
            "previousCounters names unshipped platform(s): " + ", ".join(sorted(baseline_platforms))
        )

    return Matrix(
        platforms=tuple(platforms),
        public_version=public_versions[0] if public_versions else None,
        previous_counters=previous_counters,
        targets=tuple(targets),
    )


_VERSION_ASSIGNMENT = re.compile(r"""version\s*[:=]\s*["']([^"']+)["']""")


def read_source_version(path: Path) -> str:
    """Read the public version from an explicitly passed source file.

    Plain files (the Mac ``VERSION`` file) contribute their first non-empty
    line; sources carrying a ``version: "..."`` assignment (``app.config.ts``)
    contribute that value; JSON sources contribute their ``version`` (or
    ``expo.version``) field. Only the given path is read.
    """
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as error:
        raise MetadataError(f"{path}: {error}") from error
    if not text.strip():
        raise MetadataError(f"{path}: source file is empty")
    if path.suffix == ".json":
        try:
            raw = json.loads(text)
        except json.JSONDecodeError as error:
            raise MetadataError(f"{path}: invalid JSON: {error}") from error
        if isinstance(raw, dict):
            for key in ("version",):
                value = raw.get(key)
                if isinstance(value, str) and value.strip():
                    return value.strip()
            expo = raw.get("expo")
            if isinstance(expo, dict):
                value = expo.get("version")
                if isinstance(value, str) and value.strip():
                    return value.strip()
        raise MetadataError(f"{path}: JSON source file has no version field")
    match = _VERSION_ASSIGNMENT.search(text)
    if match and match.group(1).strip():
        return match.group(1).strip()
    for line in text.splitlines():
        stripped = line.strip()
        if stripped:
            return stripped
    raise MetadataError(f"{path}: source file is empty")


def resolve_source_target(matrix: Matrix, label: str) -> Target:
    """Resolve a ``--source-file`` label to its matrix target.

    Accepts ``platform/target``, a bare target name, or a bare platform name
    when that platform owns exactly one target.
    """
    cleaned = label.strip()
    if not cleaned:
        raise MetadataError("--source-file label must be a non-empty string")
    for target in matrix.targets:
        if target.label == cleaned or target.name == cleaned:
            return target
    platform_hits = [target for target in matrix.targets if target.platform == cleaned]
    if len(platform_hits) == 1:
        return platform_hits[0]
    if len(platform_hits) > 1:
        raise MetadataError(
            f"--source-file label {cleaned!r} is ambiguous: "
            + ", ".join(target.label for target in platform_hits)
        )
    known = ", ".join(target.label for target in matrix.targets)
    raise MetadataError(f"--source-file label {cleaned!r} matches no target (known: {known})")


def load_source_versions(
    matrix: Matrix, specs: Sequence[str]
) -> dict[str, tuple[str, str]]:
    """Map canonical target labels to ``(actual version, source path)``.

    Only the paths named in ``specs`` (``TARGET=PATH``) are read; a missing or
    unreadable file raises MetadataError so it can never pass silently.
    """
    checked: dict[str, tuple[str, str]] = {}
    for spec in specs:
        label, separator, raw_path = spec.partition("=")
        if not separator or not label.strip() or not raw_path.strip():
            raise MetadataError(
                f"--source-file {spec!r} must look like TARGET=PATH "
                "(example: mac/mac-desktop=../mac-checkout/VERSION)"
            )
        target = resolve_source_target(matrix, label)
        if target.label in checked:
            raise MetadataError(f"--source-file given twice for {target.label}")
        path = Path(raw_path.strip())
        checked[target.label] = (read_source_version(path), str(path))
    return checked


def evaluate(
    matrix: Matrix,
    source_versions: Mapping[str, tuple[str, str]] | None = None,
) -> Report:
    targets = matrix.targets
    failures: list[str] = []

    by_platform: dict[str, list[Target]] = {}
    for target in targets:
        by_platform.setdefault(target.platform, []).append(target)

    for platform in matrix.platforms:
        if platform not in by_platform:
            failures.append(f"{platform}: missing shipped platform (no partial rollout)")
    for platform in by_platform:
        if platform not in matrix.platforms:
            failures.append(f"{platform}: target is outside the declared shipped platform set")

    version_owner = targets[0]
    for target in targets[1:]:
        if target.public_version != version_owner.public_version:
            failures.append(
                f"{target.label}: public version {target.public_version!r} differs from "
                f"{version_owner.label} {version_owner.public_version!r}"
            )
            break
    if matrix.public_version is not None:
        for target in targets:
            if target.public_version != matrix.public_version:
                failures.append(
                    f"{target.label}: public version {target.public_version!r} does not match "
                    f"the release's {matrix.public_version!r}"
                )
                break

    commit_owner = targets[0]
    for target in targets[1:]:
        if target.commit != commit_owner.commit:
            failures.append(
                f"{target.label}: commit {target.commit!r} differs from "
                f"{commit_owner.label} {commit_owner.commit!r}"
            )
            break

    for platform in matrix.platforms:
        seen: set[int] = set()
        previous = matrix.previous_counters.get(platform)
        for target in by_platform.get(platform, []):
            if target.native_counter in seen:
                failures.append(
                    f"{target.label}: duplicate native counter {target.native_counter} "
                    f"for platform {platform}"
                )
                break
            if previous is not None and target.native_counter <= previous:
                failures.append(
                    f"{target.label}: native counter {target.native_counter} is not greater "
                    f"than {previous} for platform {platform}"
                )
                break
            seen.add(target.native_counter)
            previous = target.native_counter

    seen_digests: dict[str, Target] = {}
    for target in targets:
        if target.artifact_digest != target.expected_artifact_digest:
            failures.append(
                f"{target.label}: artifact digest {target.artifact_digest!r} does not match "
                f"expected {target.expected_artifact_digest!r}"
            )
        elif target.artifact_digest in seen_digests:
            failures.append(
                f"{target.label}: artifact digest is shared with "
                f"{seen_digests[target.artifact_digest].label}"
            )
        else:
            seen_digests[target.artifact_digest] = target

    for target in targets:
        if target.signing_identity != target.expected_signing_identity:
            failures.append(
                f"{target.label}: signing identity {target.signing_identity!r} does not match "
                f"expected {target.expected_signing_identity!r}"
            )

    if source_versions:
        by_label = {target.label: target for target in targets}
        for label in sorted(source_versions):
            actual, source_path = source_versions[label]
            target = by_label.get(label)
            if target is None:
                failures.append(
                    f"{label}: source file {source_path} names an unknown target"
                )
            elif actual != target.public_version:
                failures.append(
                    f"{target.label}: public version {target.public_version!r} does not match "
                    f"{source_path} version {actual!r}"
                )

    return Report(matrix=matrix, failures=tuple(failures))


def format_report(report: Report) -> str:
    headers = ("platform", "target", "version", "counter", "commit", "digest", "signer")
    rows = [
        (
            target.platform,
            target.name,
            target.public_version,
            str(target.native_counter),
            target.commit,
            target.artifact_digest,
            target.signing_identity,
        )
        for target in report.matrix.targets
    ]
    widths = [
        max(len(headers[index]), *(len(row[index]) for row in rows))
        for index in range(len(headers))
    ]

    def line(values: Sequence[str]) -> str:
        return "  ".join(value.ljust(width) for value, width in zip(values, widths)).rstrip()

    lines = [
        "Dry run: metadata only; no build, stage, install, sign, push, tag, or version reservation.",
        "",
        line(headers),
        line(tuple("-" * width for width in widths)),
        *(line(row) for row in rows),
        "",
    ]
    if report.ok:
        lines.append("Result: PASS")
    else:
        lines.append("Result: FAIL")
        lines.append(f"First failure: {report.failures[0]}")
        if len(report.failures) > 1:
            lines.append(f"({len(report.failures)} failures total; only the first is shown)")
    return "\n".join(lines)


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Dry-run gate for one AppShare release across all shipped targets.",
    )
    parser.add_argument(
        "metadata",
        nargs="+",
        type=Path,
        metavar="METADATA.json",
        help="release metadata JSON; only these paths are read",
    )
    parser.add_argument(
        "--source-file",
        action="append",
        default=[],
        metavar="TARGET=PATH",
        help="check a target's public version against the file it comes from "
        "(example: --source-file mac/mac-desktop=../mac-checkout/VERSION, "
        "or --source-file ios/ios-appstore=apps/mobile/app.config.ts); "
        "only the named paths are read",
    )
    args = parser.parse_args(argv)

    try:
        matrix = load_matrix(args.metadata)
        source_versions = load_source_versions(matrix, args.source_file)
    except MetadataError as error:
        print(f"Metadata error: {error}", file=sys.stderr)
        return EXIT_METADATA_ERROR

    report = evaluate(matrix, source_versions)
    print(format_report(report))
    return EXIT_OK if report.ok else EXIT_GATE_FAILED


if __name__ == "__main__":
    raise SystemExit(main())
