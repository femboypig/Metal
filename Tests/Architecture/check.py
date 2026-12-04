"""Check the package graph and the native composition boundary."""
from pathlib import Path
import re

root = Path(__file__).resolve().parents[2]
modules = root / "Metal/Modules"
manifest = (modules / "Package.swift").read_text()
graph = {}
for name, deps in re.findall(r'\.target\(name: "([^"]+)", (?:dependencies: \[([^\]]*)\], )?path:', manifest):
    graph[name] = set(re.findall(r'"([^"]+)"', deps))

assert {"Core", "Audio", "Library", "Player", "Match", "Index", "Lyrics", "Design", "Bridge"} <= graph.keys()
closed = set()
visiting = set()

def visit(name):
    assert name in graph, name
    assert name not in visiting, f"Dependency cycle at {name}"
    if name in closed:
        return
    visiting.add(name)
    for dependency in graph[name]:
        visit(dependency)
    visiting.remove(name)
    closed.add(name)

for target in graph:
    visit(target)
    for swift in (modules / target).rglob("*.swift"):
        imports = set(re.findall(r'^import (\w+)', swift.read_text(), re.M))
        assert not imports.intersection(graph.keys()) - graph[target], f"Undeclared import in {swift}"
        assert not re.search(r'\b(?:extension|class) ViewController\b', swift.read_text()), swift

for target in ("Core", "Audio", "Match", "Index"):
    assert not any(re.search(r'^import UIKit\b', s.read_text(), re.M) for s in (modules / target).rglob("*.swift"))
assert graph["Core"] == graph["Bridge"] == set()
assert "Match" not in graph["Player"] and "Player" not in graph["Match"]
assert graph["Audio"] == {"Core"}
assert all(p.is_file() for p in (modules / "Player/Engine.swift", modules / "Index/Worker.swift", modules / "Library/Store.swift"))

project = (root / "Metal.xcodeproj/project.pbxproj").read_text()
assert project.count("relativePath = Metal/Modules") == 1
assert all(f"productName = {target};" in project for target in graph)
app_sources = list((root / "Metal/App").rglob("*.swift"))
app_names = [source.name for source in app_sources]
assert len(app_names) == len(set(app_names)), "Conflicting source names in the app target"
assert not list((root / "Metal").glob("*.swift")), "App Swift files belong under App or Modules"
for source in app_sources:
    path = source.relative_to(root / "Metal")
    assert project.count(f'path = "{path}"') == 1, f"Missing project reference: {path}"
    assert project.count(f"/* {source.name} in Sources */") == 2, f"Missing build phase entry: {path}"
fixture_scripts = list((root / ".github/workflows").glob("*.yml"))
fixture_scripts.append(root / "Tests/RunLyricsViewportChecks.sh")
for script in fixture_scripts:
    for source in re.findall(r"\bMetal/Modules/[\w/.-]+\.swift\b", script.read_text()):
        assert (root / source).is_file(), f"Missing source {source} in {script.relative_to(root)}"
    for line in script.read_text().splitlines():
        if " swiftc " not in line:
            continue
        direct_sources = re.findall(r"\b[\w/.-]+\.swift\b", line)
        names = [Path(source).name for source in direct_sources]
        assert len(names) == len(set(names)), f"Conflicting source names in {script.relative_to(root)}"
print(f"Verified {len(graph)} Swift targets and native linkage")
