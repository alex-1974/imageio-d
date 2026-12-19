# Independent final bounded Dunia preview review

Reviewed 2026-12-08. One actionable P2 finding remains in enforcement of the declared one-IFD profile. No ownership, numeric-oracle, typed ROI translation, or theme-preservation defect was observed within the executed cases. This is a separate final review, not a relabeling of the author's replay or hosted CI.

## Exact identities and method

- Repository: `/home/alexander/Dokumente/ChatGPT/dunia-image-pipeline`.
- Reviewed commit: `a11e795d252733aee7c143fc78fb281bc2eaadef`.
- Comparison base: `9f0a6c182b02fa75434ac09987d239156506271e` (develop).
- Private imageio provider: `b9b922948a335464981cfbbe1d665d76cfb9aed1`.
- Provider implementation source: `caccd095f1d395b4495030fddddda609fbbde2d1`; the provider's `source/` diff between these commits is empty.
- Executable exercised: `/home/alexander/Dokumente/ChatGPT/dunia-image-pipeline/.qualification/develop-packages/candidate/preview`.
- Executable SHA-256: `d0c0f3a2a3fe901fb34c6f1e0fd80e69d6056e722c430b3d306ea72ccfa4f21a`.
- Reviewed preview module SHA-256: `b6e4ac83d2a382500abb2cb37e20af5a97b18770be3840e830d5d71696d694ef`.

Dunia was frozen using `git archive` of the exact reviewed commit into `frozen/`. All executable runs use the supplied final binary. Its hash and all three frozen preview source hashes match the committed author replay evidence. I did not rebuild the executable, so this is not an independently reproduced binary build. The retained build report identifies its last candidate cell as LDC 1.43.0 checked-optimized.

The vendor's 248 regular files in an independently generated archive of exact provider `b9b9229` match the private vendor snapshot byte-for-byte. Sixty tracked provider evidence files are omitted by the archive export rules; their absence is not source drift. See `verification.json` and `provider-archive.tar`.

## Policy check

Read the target repository's `AGENTS.md` and relevant portions of all nine canonical `.workspace/` documents: README, ROADMAP, DESIGN_PRINCIPLES, DLANG_PRACTICES, RESEARCH, QUALITY_GATES, GIT_GITHUB_WORKFLOW, REPOSITORY_STANDARD, and TOOLCHAIN_ISSUES. Relevant rules include independent packages/application orchestration, explicit retained versus borrowed ownership, validated-state provenance, normal malformed-input failure, observable failure state, exact-head evidence, and separate preparation/publication. Also inspected repository README/ROADMAP, preview guide, qualification guide and integration/follow-up evidence. No nested target source instructions were found. Policy hashes are retained separately.

## Actionable finding

### F1 — [P2] Reject SubIFDs as part of the promised one-IFD profile

Location: `preview/source/preview.d:182-188`, especially line 186 (`info.nextIfdOffset == 0`).

The application explicitly limits this slice to separate level files and excludes embedded overviews. Checking the NextIFD pointer alone does not enforce that boundary: a TIFF can have a zero NextIFD and an embedded reduced-resolution image through SubIFDs tag 330. The exact qualified imageio inspection switch ignores tag 330, so Dunia cannot see this second image through `TiffImageInfo` and accepts the container.

Confirmed reproduction:

```sh
python3 /tmp/dunia-final-independent-review/novel.py
/home/alexander/Dokumente/ChatGPT/dunia-image-pipeline/.qualification/develop-packages/candidate/preview /tmp/dunia-final-independent-review/novel/subifd-real.json
```

The second command exits 0, emits `fine-published`, exports both frames, and writes a complete receipt. Its fine RGB TIFF has a 5x3 base IFD with NextIFD=0 and tag 330 pointing to a valid 3x2 reduced-resolution RGB IFD at byte 198. GDAL 3.13.3 independently opens it without warnings and reports the 3x2 overview for all three RGB bands. `subifd-gdal.json` retains that result.

A self-referential SubIFD tag is also accepted (`subifd-self`). As a differential control, linking the exact same real second directory through NextIFD makes the preview exit 1 before fine publication, with no output directory. See `subifd-control-results.json`.

Impact: unsupported embedded-overview containers cross the declared application admission boundary and are exported as successful runs. The current decoder still reads the first IFD; this probe does not show wrong pixels, traversal of the SubIFD cycle, memory corruption, or an unbounded allocation. This is a normal-priority contract/enforcement defect, not a critical decoder vulnerability.

Requested correction: preserve technical SubIFD presence/count in provider inspection and reject it in this bounded application profile; retain the valid embedded-overview and NextIFD control as regressions. Requalify the exact resulting candidate and Dunia commits. Avoid adding a second TIFF parser to Dunia. The provider remains prepare-only under the user's instruction; this finding authorizes no release or publication.

## Theme/module/root recipe preservation check

`git diff` from the exact base to reviewed head is empty for `source/`, `dub.sdl`, and tracked root selections. The existing `source/app.d`, `source/dunia/theme/selection.d`, and root recipe are unchanged. `root-preservation.diff` retains the empty comparison.

Preview has its own recipe and source tree. Root CI only gains execution of the original application. Preview resolves the released imagery 0.5.0/color 0.4.0 generation in its separate package; the root retains its original color development path. The package separation is justified by incompatible dependency API generations and avoids introducing preview sources into the root source path. No combined executable or GUI integration was demonstrated or inferred.

## Ownership, provenance, grid and typed ROI check

The existing 26-case reader checker was run unmodified from the frozen commit and all 26 expected exits and its scalar, geometry, mask/statistics and retained-output assertions pass. This includes signed NIR rejection, five fine cancellation boundaries, valid translated origin, linked NextIFD rejection, and the 16,384-pixel ROI boundary.

The independent additional constant-channel oracle uses a 5x3 -> 3x2 pyramid with an odd outward-rounded ROI. It verifies exact float32 RGB output, the scalar `(NIR-red)/(NIR+red)` response, level/grid/revision metadata, translated affine, extent and pixel center. Both manifest origins start on their admission limits (+1e9 X and -1e9 Y), and the fine ROI translates beyond both limits successfully. This confirms the typed-grid fix does not reapply parent input-origin validation.

Source inspection agrees with the runtime checks: decoder storage is poisoned after independent native materialization; scalar providers retain leases in object fields; views are borrowed during each callback; spectral samples are copied before callback return; fine work builds a local frame and replaces current only after completion. Export occurs after retained frame owners are detached from session state. No application `@trusted` pixel boundary was introduced.

## Malformed JSON/TIFF failure check

The additional suite runs 47 invocations, with a separate 48th invocation for the NextIFD differential control. It does not duplicate the full compiler matrix. The 47-invocation suite has 44 expected exits and three diagnostic mismatches: two SubIFD probes underlying F1 and a malformed ExtraSamples probe discussed below. The separate control passes.

Structural JSON cases cover empty/short/wrong-type coarse targets, malformed ROI/affine shapes, wrong numeric types, empty/wrong-type levels, missing required keys, root null/array/integer, truncated syntax, invalid UTF-8, an oversized manifest and 2,000 nested arrays. All invalid cases reject normally with exit 1 and no fresh exports. A three-element coarse target is accepted, with the third item ignored; this is a schema-strictness observation without a demonstrated semantic failure.

TIFF cases cover signed/mixed/duplicate/wrong-count/wrong-type SampleFormat, unsupported predictor, empty/truncated headers/directories, and an out-of-file IFD offset. These reject with exit 1 before fine publication and without fresh exports. Existing-reader tests additionally cover embedded NoData and dimension/file/ROI budget failures.

`extra-alpha-tag` appends ExtraSamples=2 to an otherwise three-sample RGB TIFF. Preview accepts it. This malformed combination is not a valid four-sample RGBA file, and GDAL also reports three RGB bands without warnings. It therefore does not establish a valid alpha-bearing input bypass or wrong output alpha semantics. I retain the failed strict-rejection probe as a hardening observation, not a second actionable P2 finding. Orientation 4/6 tags also do not cause rejection; no orientation normalization qualification is inferred from these raw numeric-channel cases.

## Publication failure check

A fine-stage malformed TIFF after coarse completion leaves all three pre-existing exports byte-for-byte unchanged. Stderr coarse publication is an in-memory event; a failing serial run does not export its completed coarse candidate. This agrees with the documented boundary.

A deliberate filesystem failure on replacement of the second export file produces exit 1 after the first file has been replaced. The old receipt remains and `current.json.tmp` remains. This demonstrates the explicitly documented lack of three-file bundle atomicity; it is not a newly discovered transactional guarantee violation. Consumers must use separate output directories and must not interpret an old receipt after a failed invocation as a new completed run. No crash-durability, concurrent-writer or adversarial-output-directory guarantee was tested or inferred.

## Integration/qualification limits

The user reports all hosted preview/theme checks green at `a11e795`; I did not independently query GitHub. I inspected the seven-cell retained qualification and eight-stage actual recipe integration reports and checked current source hashes, but did not rerun their matrix or count those author runs as my own. No DDox run, release-decoder acceptance, GUI/viewport/cache acceptance, realistic multi-tool scene review, performance result, peak-memory bound, parser-fuzz proof, OOM recovery, or arbitrary lifetime/Result composition guarantee follows from this bounded review.

This review is one independent reviewer. No additional reviewer agents were spawned; agent delegation tools were unavailable in this session. The source checkout remains clean at the exact reviewed commit. No source changes, commits, pushes, merges, issue comments, register edits, releases, or publication were performed. The main coordinator can retain this evidence and update imagery tracking independently.

## Retained artifacts and commands

- `frozen/`: committed Dunia archive, including the unmodified reader checker.
- `identities.json`, `verification.json`, `policy-sha256.json`, `frozen-files.txt`, `root-preservation.diff`: exact identity and preservation evidence.
- `replay.log`, `replay/results.json`, `replay/sha256.json`, `replay/cases/`: all 26 reader replay cases and outputs.
- `novel.py`, `novel.log`, `novel-results.json`, `novel/`: final additional probes and all generated manifests/TIFFs/outputs/stdout/stderr.
- `subifd-control.py`, `subifd-control.log`, `subifd-control-results.json`: same-directory NextIFD control.
- `subifd-gdal.json`, `subifd-gdal.stderr`, `extra-alpha-gdal.json`, `extra-alpha-gdal.stderr`, `external-tool-versions.txt`: independent TIFF inspection.
- `novel-first-run/`, `novel-first-results.json`, `novel-first.log`: preliminary probes retained honestly; the final real-overview fixture adds the reduced-resolution NewSubfileType marker and is the basis for GDAL confirmation. Preliminary repetitions are not counted as additional coverage.
- `findings.json`: compact actionable finding for the coordinator.
- `sha256.json`: final review artifact hashes.

Reader replay command:

```sh
python3 /tmp/dunia-final-independent-review/frozen/tests/review/cli.py /home/alexander/Dokumente/ChatGPT/dunia-image-pipeline/.qualification/develop-packages/candidate/preview /tmp/dunia-final-independent-review/replay
python3 /tmp/dunia-final-independent-review/novel.py
python3 /tmp/dunia-final-independent-review/subifd-control.py
gdalinfo -json /tmp/dunia-final-independent-review/novel/subifd-real.tif
```

The novel script expects a fresh `novel/` directory because it intentionally leaves a blocking output directory in its filesystem-failure fixture. Preserve or move the prior evidence directory before replaying.
