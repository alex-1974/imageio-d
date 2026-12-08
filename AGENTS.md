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

**Status: bounded public package since the 0.1.x releases.** The README and
released format contracts define the admitted subset. Earlier research notes
remain historical evidence; they do not erase the existing public package.
Maintenance of that admitted subset is allowed under its qualification gates.
Research outside it is not implementation admission: only promote a concrete,
tested, independently useful consumer capability after the relevant workspace
gates. Release-tag creation remains a deliberate maintainer decision.
