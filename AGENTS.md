# Repository Engineering Context

This research repository is part of the `d-geospatial-workspace` project family.
Before decisions concerning architecture, API, implementation, testing, CI,
repository structure, release, performance, numerical behaviour, or toolchain,
read this repository's README / ROADMAP / RESEARCH and the current canonical
workspace documents linked under `.workspace/` when available.

Canonical workspace files:
- `.workspace/README.md`
- `.workspace/ROADMAP.md`
- `.workspace/DESIGN_PRINCIPLES.md`
- `.workspace/DLANG_PRACTICES.md`
- `.workspace/RESEARCH.md`
- `.workspace/QUALITY_GATES.md`
- `.workspace/GIT_GITHUB_WORKFLOW.md`
- `.workspace/REPOSITORY_STANDARD.md`
- `.workspace/TOOLCHAIN_ISSUES.md`

If `.workspace/` is unavailable, do not fabricate its contents; obtain the
current canonical documents before making changes. This repository's research
notes specialize but must not silently contradict them. Preserve research
and active branch evidence. Work outside this repository requires an explicit
request.

**Status: bounded public 0.1.x package; v0.1.1 is already released.**
The earlier research-only paragraph contradicted the existing published tag and
README. This branch forward-integrates only that already-published main baseline
and adds compiler qualification. It does not admit new image semantics or merge
or publish the separately held 0.1.2 candidate. Broader research still requires
its own explicit admission and gates.
