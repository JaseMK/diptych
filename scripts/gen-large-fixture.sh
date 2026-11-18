#!/bin/zsh
# Writes Fixtures/large.md (~20,000 lines, ~1 MB) for performance testing. Gitignored.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY'
import random
random.seed(7)
words = "lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod tempor incididunt ut labore et dolore magna aliqua".split()
out = []
for s in range(1, 401):
    out.append(f"## Section {s}\n")
    for p in range(4):
        out.append(" ".join(random.choice(words) for _ in range(40)) + " **bold** and `code` and [link](https://example.com).\n")
    out.append("- item one\n- item two\n  - nested *item*\n")
    out.append("```swift\nlet x = 42\nprint(\"value: \\(x)\")\n```\n")
    out.append("| a | b |\n|---|---|\n| 1 | 2 |\n")
open("Fixtures/large.md", "w").write("# Large fixture\n\n" + "\n".join(out))
PY
wc -l Fixtures/large.md
