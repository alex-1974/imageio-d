# 0.1.2 TIFF maintenance candidate qualification

## SubIFD admission-fact correction

Production source9ba87c56fee4e2a0a16e4a205dea520e9c000032 additionally preserves
raw tag330 presence and its first count in public TiffImageInfo. A zero count or
invalid type cannot masquerade as absence. This is additive technical inspection
metadata, with no child offset validation, traversal, decoding or format admission.
It lets a strict consumer reject embedded overviews instead of adding a second
TIFF parser to the application. The original independent Dunia F1 and GDAL
confirmation of a valid embedded overview are retained separately.

All six exact compilers with DUB1.40 pass eleven actual unit modules, ordinary
release,48-file GDAL control,99-case native corpus and20 additional metadata
presence/count controls over classic/BigTIFF and both byte orders. The metadata
controls distinguish absent,present0,present1,present2 and invalid-type presence,
including preservation through planning and decoded-source metadata. They do
not claim validation of child directories. Archive writer runtime passes floor
DMD/latest LDC; serial DDox passes and renders both public fields. Raw receipts
and their SHA256 identities are retained. Earlier broader checks retain their
original source scope; final-head hosted full workflows requalify this source.

Publication remains explicitly held by the maintainer. No main/tag/release/
registry/Pages change is authorized or performed.

## Earlier native/sample-format correction receipt

The earlier native/sample-format correction source is `caccd095f1d395b4495030fddddda609fbbde2d1`.
All six controlled compilers pass eleven actual unit modules, ordinary release,
the 48-file GDAL control and the expanded 99-case native regression. The
`final-six-compilers.log` retains that full rerun. Broader fifteen-stage gates
and serial DDox were repeated at `795cb2e` (separately named logs); subsequent
source changes only distinguish SampleFormat presence from its invalid type.
Final-head hosted workflows requalify the complete candidate again.

The independent four-endpoint follow-up at ae7ff79 confirms the original
Predictor 2/signed findings are fixed, including truly compact Deflate and
strip/tile controls; it finds a remaining invalid-type-zero sentinel error.
The final source counts occurrences separately. Its independent targeted
confirmation replays the original four malformed fixtures plus an absent-tag
positive control on DMD floor/LDC upper endpoints, all passing. That last
confirmation is fifteen requests per endpoint, not a fictional four-compiler
or whole-matrix reviewer rerun. Source-inspected duplicate rejection and the
expanded author matrix remain separate evidence.

## Independent review corrections

The focused independent review of 526cdf8 found two release-relevant native
sample defects: UInt16 Predictor 2 added individual bytes without carry, and
SampleFormat was ignored so signed values could be mislabeled unsigned.
Those primitives predated the candidate, but the component-depth fix exposed
additional affected inputs. The candidate now adds whole component words in
file byte order and rejects explicit non-unsigned/mixed/malformed formats
before planning or returning unsigned pixels. A related compressed-strip
guard now compares encoded and decoded sizes only for uncompressed data.

The new public `experiments/native_tiff_regression` reuses the independent
fixture generator and consumer, with additional independently GDAL-checked
strip/tile/byte-order/word-carry/compression cases and signed/float/undefined/
mixed rejection controls. It checks 99 cases, 74 positive native controls
(6729 GDAL scalars), and 8356 exact whole/ROI scalar comparisons per compiler.
The generator includes asymmetric bytes, unlike the earlier scaled-u8 RGB
control; it also exercises genuinely smaller compressed strips. The final
six-version and broader gate reruns are recorded separately from the earlier
receipts below; earlier source hashes are not passed off as the changed code.

Original reports, snapshots, sources and final independent correction receipt
remain under the `independent-review/` evidence directory. Raw `.log` files
are explicitly tracked despite the repository's build-log ignore pattern;
the checksums alone are not substituted for the actual receipts.

## Earlier candidate receipts

This candidate corrects the already released uniform-component TIFF read
contract. It does not add a format, assign RGB/spectral/CRS semantics, publish
a version, or establish a deployed Dunia viewport integration.

Production fixes are commit `ea65f51f11f415491ee5ebe78f3594b1cdc3b9fd`, based on
the affected v0.1.1 release. Harness commit `f4056b9` adds explicit compiler
selection and fixed-DUB comparison. Metadata/status/archive-run corrections
are `ee900631d04d1c7cc5fc544de35b9c7758096997`. Source modules are unchanged
through these latter commits.

`matrix.log` retains six actual Linux x86-64 compiler runs: DMD 2.111.0,
2.112.1, 2.113.0 and LDC 1.41.0, 1.42.0, 1.43.0, DUB 1.40.0. Each passes
eleven unittest modules, ordinary release build, and the independent GDAL
48-file/192-ROI/49,824-exact-scalar control. This run preceded the metadata
bump and therefore prints version 0.1.1; it is not misrepresented as a
six-version rerun of changed metadata or workflow files.

`staged-all-gates.log` qualifies the committed ee90063 candidate, using actual
DMD 2.111.0 and LDC 1.43.0 exposed as the historical scripts' `dmd`/`ldc2`
names in a private PATH; `dub` is DUB 1.40.0 in that same private directory.
It passes the complete existing fifteen-stage sequence: units, actual clean
source-archive runtime with assertions, review hygiene, GeoTIFF inspection,
range/overview/COG, JPEG, PNG, raster handoff, public TIFF read/write, public
JPEG/PNG and TIFF→processing→PNG roundtrip. The historical relative dependency
layout was reproduced in a detached worktree under the local cache, with
symlinks to installed compression-d 0.3.0, transport-d 0.2.1 and raster-d 0.5.5
source; no global DUB registration or original checkout was modified. A first
run from the new differently nested worktree failed because an experimental
relative compression source path was absent; this setup failure is not
counted as a passed qualification or hidden as a decoder defect.

`docs.log` records a successful serial DDox build on ee90063. The logs are
checksummed in `sha256.json`. Dependency/source identities are recorded
separately in `identity.json`. Hosted checks must pass on the final PR head
before integration. Release-tag creation remains a deliberate maintainer
decision under the canonical Git workflow; no main/tag/registry/Pages change
has been performed by this qualification work.

The original research-only root wording contradicted the existing tagged
public package. README, AGENTS, ROADMAP and RESEARCH now distinguish that
historical plan from maintenance of the admitted 0.1.x subset. Broader format
admission, application acceptance and imagery-d #145/#146 remain separate.
