"""Check that every Blood support claim points into the live suite."""
from collections import Counter
from pathlib import Path
import re

from parity import CASES, ROOT

MATRIX = ROOT / "docs/parity.md"
TESTS = Path("pkg/sdk-core/tests")
SUITE = TESTS / "integ_tests"
LINK = re.compile(r"\[([^]]+)\]\(\.\./([\w./-]+)#L([1-9]\d*)\)")
FIXTURES = {
    "activity": TESTS / "fixtures/activities/main.blood",
    "client": TESTS / "fixtures/clientdemo/main.blood",
    "calls": Path("pkg/sdk/examples/eager_start/main.blood"),
    "codec": Path("pkg/sdk/examples/data_converter/main.blood"),
    "conversion": TESTS / "fixtures/conversion/main.blood",
    "context": Path("pkg/sdk/examples/workflow_context/workflows.blood"),
    "deployment": Path("pkg/sdk/examples/deployment/main.blood"),
    "runtime": TESTS / "fixtures/runtime/main.blood",
    "slots": TESTS / "otlp.py",
    "standalone_nexus": Path("pkg/sdk/examples/hello_nexus/standalone.blood"),
    "schedule": Path("pkg/sdk/examples/schedules/main.blood"),
    "wasm": TESTS / "fixtures/wasmdemo/main.blood",
    "mtls": TESTS / "mtls.mjs",
    "rust": SUITE / "rust/src/main.rs",
}


def check(matrix):
    live = Path("etc/verify-live")
    commands = "\n".join(line.partition("#")[0] for line in (ROOT / live).read_text().splitlines())
    scripts = re.findall(r'"\$suite"/(\w+)\.sh "\$port"', commands)
    parity = (ROOT / "etc/verify-parity").read_text()
    scripts += re.findall(r'ROOT / "pkg/sdk-core/tests/integ_tests/(\w+)\.sh"', parity)
    sources = {live, TESTS / "upgrade_handlers.py"}
    sources.update(SUITE / name for name in re.findall(r'ROOT / "pkg/sdk-core/tests/integ_tests/(\w+\.py)"', parity))
    for script in scripts:
        sources.add(SUITE / f"{script}.sh")
        if script in FIXTURES:
            sources.add(FIXTURES[script])
    if "rust" in scripts:
        sources.add(TESTS / "parity.py")

    counts = Counter()
    cases = set()
    for n, row in enumerate(matrix.splitlines(), 1):
        if not row.startswith("|") or row.startswith(("| Feature |", "| ---")):
            continue
        cells = [cell.strip() for cell in row.strip("|").split("|")]
        if len(cells) != 5 or not all(cells):
            raise ValueError(f"line {n}: expected five populated cells")
        feature, status, _, _, tests = cells
        counts[status] += 1
        if status in ("No", "Unverified"):
            continue
        if status not in ("Yes", "Partial"):
            raise ValueError(f"line {n}: unknown Blood status {status}")
        if tests.startswith("Paired ") != ("tests/parity.py#" in tests):
            raise ValueError(f"line {n}: label paired cases with Paired")
        for ref in tests.removeprefix("Paired ").split(", "):
            match = LINK.fullmatch(ref)
            if not match:
                raise ValueError(f"line {n}: {feature} needs a live test link")
            label, path, line = match.groups()
            if Path(path) not in sources:
                raise ValueError(f"line {n}: {path} is outside the live suite")
            lines = (ROOT / path).read_text().splitlines()
            if int(line) > len(lines) or not lines[int(line) - 1].strip():
                raise ValueError(f"line {n}: stale test link {ref}")
            if Path(path) == TESTS / "parity.py":
                case = label.partition(" · ")[0]
                if case not in CASES:
                    raise ValueError(f"line {n}: unknown paired case {case}")
                cases.add(case)
    missing = CASES.keys() - cases
    if missing:
        raise ValueError(f"missing paired cases: {sorted(missing)}")
    return counts


if __name__ == "__main__":
    try:
        counts = check(MATRIX.read_text())
    except ValueError as error:
        raise SystemExit(f"{MATRIX}: {error}")
    print("Parity matrix:", ", ".join(f"{count} {key}" for key, count in sorted(counts.items())))
