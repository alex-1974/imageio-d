# Targeted independent confirmation

Frozen source: `caccd095f1d395b4495030fddddda609fbbde2d1`.

**The remaining type-zero finding is corrected for the exact cases replayed.
Scoped no additional findings; not full release approval.**

## Retained malformed-tag checks

Reused the four fixtures byte-for-byte from the previous independent review:

- Classic little-endian: SampleFormat type 0/count 3 and type 0/count 0.
- BigTIFF big-endian: SampleFormat type 0/count 3 and type 0/count 0.

Every whole/cropped request now returns `unsupportedLayout` from **both
planning and decoding**, with no pixel payload. There are three requests per
fixture. Inspection remains successful, which is consistent with the separate
inspection and decoding contracts.

## Absent-tag unsigned control

The retained classic big-endian UInt16, three-component multi-strip fixture
has no SampleFormat tag. All three original whole/ROI requests succeed with
exact native values (33 scalar comparisons per endpoint), correct `u16`
classification, origins, strides, and planned/reported/output byte sizes.

| Actual endpoint | Four type-zero fixtures | Absent-tag positive |
| --- | --- | --- |
| DMD 2.111.0 | Pass | Pass |
| LDC 1.43.0, frontend 2.113.0 | Pass | Pass |

These are two controlled floor/upper endpoints, not a four-compiler rerun.
The execution scope is five fixtures / fifteen requests per endpoint.

## Source guard and evidence scope

The exact source diff from `795cb2e21f3098ff94f7bac7f68b0aa43bc1ab67`
adds an occurrence counter in both IFD parsers. Only zero occurrences take
the unsigned default; any present type-zero tag reaches rejection, and
multiple occurrences are rejected by `sampleFormatTags != 1`. The valid-type
count check remains unchanged. Duplicate-tag behavior was inspected in source,
not separately executed in this deliberately limited replay.

The original public `consumer.d` is unchanged. Builds use the exact frozen
Git archive and explicit installed dependency sources, with `-i -O -g` and
assertions/bounds enabled. Fixtures, requests, source diff, hashes, compiler
versions/commands, raw outputs and summaries are retained here. Reproduce
with `python3 check.py` from this directory.

No GDAL rerun, 99-case harness, full compiler/research matrix, DDox,
publication, or release approval is implied. All review writes are under
`/tmp/imageio-012-independent-review-followup-caccd09`; no source/CI/git
changes were made.
