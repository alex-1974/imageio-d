# Controlled compiler qualification

The controlled Linux x86-64 comparison uses DMD 2.111.0, 2.112.1 and 2.113.0,
LDC 1.41.0, 1.42.0 and 1.43.0, with fixed DUB 1.40.0. These are tested versions,
not a new source-compatibility promise for every older frontend/platform.
Portability/toolchain exceptions remain separate from this controlled comparison.

Run the normal suite with an explicit compiler:

```sh
DUB=dub-dlang-baseline bash check.sh dmd-2.111.0
DUB=dub-dlang-baseline bash tools/test-compiler-matrix.sh
```

The matrix runner tests units, an ordinary release build and the independent
48-file/192-ROI GDAL multi-component TIFF control per compiler. It rejects a
missing native-value regression: the runner also checks the independent
91-case Predictor-2/SampleFormat/asymmetric-value corpus. It rejects a
DUB version other than 1.40.0, prints the actual compiler/backend identity and
leaves system compilers/global DUB registrations unchanged. `check.sh` without
arguments preserves its historical bare-DMD/LDC smoke; that is not the controlled
six-version receipt. The matrix also accepts one explicit compiler executable.

The main-promotion/manual workflow pins those six versions and DUB. Existing
format/read-write/research and rolling-canary gates remain distinct. A green
configuration or an old run does not qualify every descendant; record exact
revision, dependency versions, platform and outcome with each accepted run.
