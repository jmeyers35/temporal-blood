"""Check relative links and retired instructions in the full checkout."""
from pathlib import Path
import re
from urllib.parse import unquote, urlsplit


LINK = re.compile(r"(?:\[[^]]*\]\(|^\s*\[[^]]+\]:)\s*<?([^\s)>]+)")
# The deleted diff pathspec and upgrade assertions also appear outside links.
RETIRED = re.compile(
    r"\bHANDLERS\.md\b|\b18b11d3[0-9a-f]*\b|legacy Git object"
    r"|verify_upgrade|upgrade_handlers\.py|parity-upgrade|bin/upgrade"
    r"|upgrade (?:tests?|exports?|PASS)\b|(?:parity|histories) and upgrade"
    r"|old handler history|old-to-new worker|versionless handler|result `?18\b",
    re.IGNORECASE,
)

documents = sorted(Path(".agents/skills").rglob("*.md"))
if not documents:
    raise SystemExit("No skill Markdown found under .agents/skills")

errors = []
for document in documents:
    for number, line in enumerate(document.read_text(encoding="utf-8").splitlines(), 1):
        location = f"{document}:{number}"
        for link in LINK.findall(line):
            url = urlsplit(link)
            if url.scheme or not url.path or link.startswith("/"):
                continue
            if not (document.parent / unquote(url.path)).exists():
                errors.append(f"{location}: broken relative link: {link}")
        if match := RETIRED.search(line):
            errors.append(f"{location}: retired reference: {match[0]}")

if errors:
    raise SystemExit("\n".join(errors))
print(f"Checked {len(documents)} skill documents")
