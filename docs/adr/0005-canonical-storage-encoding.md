# ADR-0005: Canonical storage encoding for scenes

- Status: **Proposed (recommendation with measurements; format NOT declared stable)**
- Blocked on: real device captures (all numbers below are synthetic), the LifeFlow revision and sync design (S5), Android decode timings
- Evidence: `packages/sketch_engine/benchmark/storage_bench.dart`, `memory_bench.dart`; raw output in `docs/sketch/results/storage_bench.txt`, `memory_bench.txt`; tests in `codec_test.dart`

## Recommendation

Canonical persisted form: the **SKCH container**: a canonical JSON structure (scene without samples) followed by one **sample block (SSB v1)** per stroke, a length table, and a CRC-32. No compression inside the engine. Canonical JSON (samples inline) stays as the debug and interchange form.

Why not freeze it: the datasets are synthetic, the container's structure part is larger than it needs to be (see below), and LifeFlow may want per-stroke storage instead of one body (decided in S5).

## Versions

| Layer | Version | Where | Policy |
|---|---|---|---|
| Document schema | `formatVersion` = 1 | structure JSON and inline JSON | newer: `UnsupportedFormatVersion`, never overwritten; older: migration registry `Map<int, Migration>` (no real migrations exist yet; the mechanism is tested with a stand-in) |
| Container | `containerVersion` = 1 (u16) | header | newer: `UnsupportedFormatVersion`; reserved flags must be 0 |
| Sample block | block version = 1 (u8) | first byte of each block | newer: `UnsupportedFormatVersion`; reserved flag bits must be 0 |

Layout: `SKCH`, u16 container version, u16 flags, u32 structure length, structure (UTF-8 JSON), u32 blob count, blob lengths (u32 each), blobs, CRC-32 of everything before it. A sample block is: version, flags (2 bits per optional column: absent, all present, sparse), varint count, float64 x column, float64 y column, zigzag-varint timestamp deltas (int64, exact), then pressure, tilt, azimuth columns (float64; sparse columns carry a presence bitmap). All little endian.

## Measurements

Windows 11, i5-12400F, Dart 3.13.2 AOT (`dart compile exe`), best of 3. 10,000 strokes, 998,231 samples, mean 100 samples per stroke. Synthetic, deterministic (`benchmark/gen.dart`): coordinates are full-entropy float64, pressure is float32 widened to float64 (what Android delivers), timestamps jitter around 120 Hz.

| Variant (lossless) | Size | Bytes/sample | Encode | Decode | + gzip size | gzip encode | gzip decode |
|---|---|---|---|---|---|---|---|
| Canonical JSON, whole document | 80.0 MB | 84.1 | 1,020 ms | 694 ms | 28.4 MB | 1,590 ms | 212 ms |
| Fixed-width float64 records, samples only | 45.7 MB | 48.0 | 26 ms | 30 ms | 21.0 MB | 577 ms | 100 ms |
| SSB v1 columnar, samples only | 25.8 MB | 27.1 | 26 ms | 67 ms | 18.0 MB | 562 ms | 78 ms |
| SSB v1 + XOR-with-previous on x and y (bench-local) | 25.8 MB | 27.1 | 51 ms | 73 ms | 17.3 MB | 580 ms | 75 ms |
| **SKCH container, whole document** | 30.2 MB | 31.7 | 189 ms | 240 ms | 18.4 MB | 588 ms | 86 ms |

With tilt and azimuth present on every sample: JSON 106.4 MB, SSB 41.0 MB, container 45.4 MB (19.0 MB gzipped). With coordinates snapped to a 1/64 grid (a best case, not a claim about devices): JSON 62.0 MB, SSB 25.8 MB, container 30.2 MB, container gzipped 8.8 MB.

Reading the numbers:

- Columnar SSB is 44 % smaller than fixed-width records and 3.1x smaller than JSON (the whole container is 2.7x smaller). SSB encoding is 39x faster than JSON; the whole container, which also writes the structure JSON and the CRC, is 5.4x faster to encode and 2.9x faster to decode.
- **Lossless compression** (gzip, level 6, `dart:io`) adds a further 40 % reduction on realistic data (30.2 to 18.4 MB) but costs 590 ms to compress the 10,000-stroke scene. Its benefit depends on data: with grid-quantized coordinates it is 3.4x. It belongs to the persistence layer (LifeFlow already has a compressing export path), not to the engine, which must stay free of `dart:io`.
- The XOR transform gains 3.8 % after gzip and doubles encode time. **Not adopted.**
- The container's structure JSON is 4.4 MB for 10,000 strokes (about 445 bytes per element): the brush configuration is repeated per stroke. A shared-style table would cut it by a large factor; to do before freezing.

**Memory when loaded** (separate process per variant, `results/memory_bench.txt`; baseline process 13 MB):

| In memory as | RSS delta | Process peak |
|---|---|---|
| Columnar `InkData` (production model) | +97 MB | 141 MB |
| One `StrokeSample` object per sample | +151 MB | 194 MB |
| Decoded JSON tree (intermediate) | +148 MB | 324 MB |
| JSON text decoded into the document | +188 MB | 362 MB |

**Random access and partial loading.** Opening a container (CRC over 30 MB plus parsing the structure) takes 130 ms; then one stroke's samples decode in about 100 microseconds, including a scan of the 10,000-entry structure. JSON has no partial read: 694 ms for any stroke. `readStroke` and `readBlob` are tested.

**Incremental updates** (10,000-stroke base):

| Change | JSON | Container |
|---|---|---|
| Add one stroke | rewrite 80 MB | structure (4.4 MB) + 4.0 KB new block |
| Move one stroke | rewrite 80 MB | structure only; 0 new bytes of samples |
| Change one stroke's color | rewrite 80 MB | structure only; 0 new bytes of samples |

Blocks are deterministic and unchanged by moves, recolors or re-ordering, so a host can store them content-addressed and share them across revisions. Whether LifeFlow stores the container as one body or the parts separately is an S5 decision.

## Compatibility and migration

JSON: self-describing, tolerant (unknown members are preserved in `extra`), trivial migrations. Binary: each layer carries its own version byte; adding an optional column needs a new block flag mode (a new block version), adding a structure member needs nothing. A block version bump keeps readers for old versions, since stored data is never rewritten silently. Migrations run on the structure JSON before validation.

## Validation and errors

Every decode path reports `SketchFormatException` with a path, a code and a message (`blob[17]: truncated: need 800 more bytes for x and y columns of 100 samples but only 12 remain`), never a bare `RangeError`. Tested: every possible truncation of a block and of a container (sampled), 300 random bit flips in a block, 200 flips in a whole container with the CRC check off, corrupt headers, reserved flags, newer versions, non-finite floats, oversize counts.

## Precision

Nothing is quantized. Coordinates, pressure, tilt and azimuth are float64; timestamps are int64; tests compare bit patterns (`-0.0`, `5e-324`, `1.8e308`, float32-origin values). The word "lossless" is used only for this. Float32 storage is not used and is not offered.

## Open questions

1. Real captures: does the compression ratio hold on S Pen data? (device checklist step 7, to add captures)
2. Shared style table to shrink the structure.
3. Whole-container versus per-stroke storage in LifeFlow, and sync granularity.
4. Decode time on Android.
