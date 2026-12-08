# Controlled compiler adoption on the released baseline

This topic forward-integrates already-published main4cbc5ee (v0.1.1) into the
older develop597b7b7 and adds a controlled Linux comparison. It contains none
of the held0.1.2 candidate production corrections or new SubIFD metadata.
No main/tag/registry/Pages/default-branch change is performed.

The comparison is DMD2.111.0/2.112.1/2.113.0 and LDC1.41.0/1.42.0/1.43.0 with
DUB1.40.0. Run DUB=dub-dlang-baseline python3 tools/test-compiler-matrix.py.
The runner verifies versions, records tool/source/dependency identities and
keeps failures visible. Fresh evidence directories prevent overwrites. Each
entry executes normal unit discovery, ordinary release build and actual runtime
of a clean Git-archive public PNG/JPEG/TIFF writer consumer with assertions.
This is the existing released subset, not native RGB/Predictor2/SubIFD acceptance
for the held0.1.2 candidate. Portability and support floors remain separate.

Fast floor pair runs on develop pushes/PRs. The full six-version comparison
runs for initial PR qualification, manually and weekly; scheduled jobs require
the workflow to exist on the remote default branch. Existing broader research/
public-format checks remain unchanged. Actual outcomes and exact-head hosted
receipts are assessed separately from workflow definitions.

All six local entries pass all three stages (18 outcomes). Eleven unit modules
execute per compiler. Raw versions, commands, dependency/source hashes and
actual archive runtime receipts are retained under evidence/compiler-matrix/
2026-12-08. Hosted exact-head acceptance is evaluated separately.
