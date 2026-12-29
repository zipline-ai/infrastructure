"""images.json must list everything an install pulls, at the versions the chart and Terraform pin."""

import json
from pathlib import Path
import re
import subprocess
import unittest

import yaml

ROOT = Path(__file__).resolve().parents[1]
CHART = ROOT / "charts/zipline-orchestration"
FILE = json.loads((ROOT / "images.json").read_text())
CLOUDS = [name for name in FILE if name not in ("description", "common")]


def section(cloud):
    """What the CLI reads for a cloud: `common` plus that cloud's section."""
    merged = {"images": {}, "charts": {}}
    for part in (FILE["common"], FILE[cloud]):
        for kind in merged:
            merged[kind].update(part.get(kind, {}))
    return merged


IMAGES = section("aws")

# Rendered with Zipline images at an example release; the file templates their tags.
RELEASE = "1.31.1"


def render(values):
    base = {
        "global": {"customer_name": "test", "version": RELEASE, "deploy_fetcher": True},
        "database": {"host": "db.example.com"},
        "orchestration": {
            "hub": {"image": "ziplineai/hub-aws", "verticleClass": "example.Hub"},
            "eval": {"image": "ziplineai/eval-aws"},
        },
        "polaris": {"bootstrap": {"rbac": {"catalog": {"storage": {"type": "S3"}}}}},
        "compute": {"enabled": True, "warmPool": {"enabled": True}},
    }
    for key, value in values.items():
        base.setdefault(key, {}).update(value)
    result = subprocess.run(
        ["helm", "template", "test", str(CHART), "-f", "-"],
        input=yaml.safe_dump(base), text=True, capture_output=True, check=True,
    )
    return set(re.findall(r'^\s*(?:- )?image: "?([^"\s]+)"?', result.stdout, re.M))


def normalize(reference):
    """docker.io/library/mysql:8.0 for any of mysql:8.0, library/mysql:8.0, ..."""
    reference = reference.split("@")[0]
    path, tag = reference.rsplit(":", 1)
    first = path.split("/")[0]
    if "." not in first:
        path = "docker.io/" + (path if "/" in path else "library/" + path)
    return f"{path}:{tag}"


def listed():
    return {
        f'{entry["source"]}:{entry["tag"].format(release=RELEASE)}' for entry in IMAGES["images"].values()
    }


class ImagesFileTest(unittest.TestCase):
    def test_chart_images_are_listed(self):
        scenarios = {
            "default": {},
            "data explorer": {"dataExplorer": {"enabled": True}},
        }
        for name, values in scenarios.items():
            with self.subTest(scenario=name):
                rendered = {normalize(image) for image in render(values)}
                # The chart's own default Spark tag is a moving nightly; installs set the release.
                rendered.discard("docker.io/ziplineai/spark:nightly")
                self.assertEqual(rendered - listed(), set())

    def test_third_party_images_are_pinned_by_digest(self):
        for name, entry in {**FILE["common"]["images"], **{
                f"{cloud}/{n}": e for cloud in CLOUDS for n, e in FILE[cloud].get("images", {}).items()}}.items():
            if "/ziplineai/" in entry["source"]:
                continue
            with self.subTest(image=name):
                self.assertRegex(entry.get("digest", ""), r"^sha256:[0-9a-f]{64}$")

    def test_terraform_pins_match(self):
        orchestration = (ROOT / "modules/zipline-orchestration/main.tf").read_text()
        images = IMAGES["images"]
        for name, component in (("starrocks-fe", "fe-ubuntu"), ("starrocks-cn", "cn-ubuntu")):
            self.assertRegex(
                orchestration,
                rf'repository = "starrocks/{component}"\s+tag\s+= "{re.escape(images[name]["tag"])}"',
            )
        self.assertIn(f'"ziplineai/flink:{images["flink"]["tag"]}"', orchestration)

    def test_helm_releases_read_chart_sources_from_file(self):
        for path in [*ROOT.glob("modules/*/*.tf"), *ROOT.glob("*/zipline-orchestration/*.tf")]:
            for block in re.findall(r'resource "helm_release".*?\n\}', path.read_text(), re.S):
                with self.subTest(file=str(path.relative_to(ROOT)), release=block.splitlines()[0]):
                    self.assertNotRegex(block, r'\n\s+(repository|version)\s+=\s+"')
                    self.assertNotRegex(block, r'\n\s+chart\s+=\s+"(?!\$\{path\.module\}/charts/)')

    def test_local_charts_match(self):
        for name, entry in IMAGES["charts"].items():
            if "path" not in entry:
                continue
            with self.subTest(chart=name):
                chart = yaml.safe_load((ROOT / entry["path"] / "Chart.yaml").read_text())
                self.assertEqual((chart["name"], chart["version"]), (name, entry["version"]))

    def test_sections_do_not_repeat_names(self):
        for cloud in CLOUDS:
            for kind in ("images", "charts"):
                with self.subTest(cloud=cloud, kind=kind):
                    self.assertEqual(
                        set(FILE["common"].get(kind, {})) & set(FILE[cloud].get(kind, {})), set())

    def test_every_entry_has_a_source(self):
        for name, entry in IMAGES["charts"].items():
            with self.subTest(chart=name):
                self.assertEqual(len({"url", "path"} & set(entry)), 1)

    def test_terraform_charts_are_listed(self):
        for path, names in (
            ("modules/zipline-kubernetes-addons/main.tf", FILE["common"]["charts"]),
            ("modules/zipline-orchestration/main.tf", FILE["common"]["charts"]),
            ("aws/zipline-orchestration", FILE["aws"]["charts"]),
        ):
            files = [ROOT / path] if path.endswith(".tf") else sorted((ROOT / path).glob("*.tf"))
            text = "".join(f.read_text() for f in files)
            for name in re.findall(r'charts\["([^"]+)"\]', text):
                with self.subTest(file=path, chart=name):
                    self.assertIn(name, names)


if __name__ == "__main__":
    unittest.main()
