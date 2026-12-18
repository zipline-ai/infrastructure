"""Check the default Helm install timeout: python3 -m unittest discover -s tests."""

from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]
MAIN = ROOT / "modules/zipline-orchestration/main.tf"
READMES = [ROOT / f"{cloud}/zipline-orchestration/README.md" for cloud in ("aws", "azure", "gcp")]

# On 2026-12-18 a healthy AWS e2e install took 4m56s against the old 300 s default,
# and earlier passing runs took 3m51s-4m4s. A timed-out install fails the apply.
DEFAULT_TIMEOUT = 600


def block(text, header):
    start = text.index(header)
    depth = 0
    for i in range(text.index("{", start), len(text)):
        depth += {"{": 1, "}": -1}.get(text[i], 0)
        if depth == 0:
            return text[start:i + 1]
    raise ValueError(f"unterminated block: {header}")


class HelmTimeoutTest(unittest.TestCase):
    def test_install_default(self):
        defaults = block(MAIN.read_text(), "install_defaults = {")
        self.assertEqual(re.search(r"^\s*helm_timeout\s*=\s*(\d+)", defaults, re.MULTILINE).group(1), str(DEFAULT_TIMEOUT))

    def test_both_releases_use_the_install_timeout(self):
        text = MAIN.read_text()
        for release in ('resource "helm_release" "this"', 'resource "helm_release" "starrocks"'):
            self.assertRegex(block(text, release), r"\n\s*timeout\s*=\s*local\.install\.helm_timeout\n", release)

    def test_readmes_document_the_default(self):
        for readme in READMES:
            row = next(line for line in readme.read_text().splitlines() if "`orchestration.install.helm_timeout`" in line)
            self.assertIn(f"| `{DEFAULT_TIMEOUT}` |", row, readme)


if __name__ == "__main__":
    unittest.main()
