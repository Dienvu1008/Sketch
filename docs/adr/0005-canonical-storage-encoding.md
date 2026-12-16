# ADR-0005: Canonical storage encoding (SKCH)

- Status: **Proposed. The architecture is approved by the owner; the format is NOT frozen.**
- Blocked on: real S Pen captures (all data below is synthetic), review of the final format contract.
- Evidence: `codec_json.dart`, `codec_binary.dart`; tests `codec_test.dart`, `storage_test.dart`; benchmarks `storage_bench.dart`, `open_bench.dart`, `memory_bench.dart`; results `docs/sketch/results/storage_bench.txt`, `open_bench.txt`, `memory_bench.txt` (S2)

## Approved conceptual model (owner decision, S3)

- One `SketchDocument` is the document-level aggregate. LifeFlow manages its identity, authorization and revisions. Strokes are **not** LifeFlow entities and get no revisions of their own.
- SKCH is the document serialization container, owned by Sketch.
- Stroke samples are independently addressable binary blocks inside it. Each block has a stable identity (its index, which the structure references), location and length (block table), and integrity (its own CRC-32).
- Moving, rotating or restyling a stroke never rewrites its sample bytes.
- General compression is left to the persistence layer. gzip is not enabled in the codec.

## Format (provisional v1)

```
'S','K','C','H'  u16 container version (1)  u16 flags (0, reserved)
u32 structure length   structure: canonical JSON (UTF-8), ink members are {"blob": i, "count": n}
u32 block count        block table: per block u32 length, u32 CRC-32 of the block
blocks                 SSB v1 sample blocks, concatenated in the structure's ink order
u32 CRC-32 of everything before it
```

The SSB v1 sample block is unchanged from S2: version byte, flags (2 bits per optional column: absent / all present / sparse with presence bitmap), varint count, float64 x and y columns, zigzag-varint int64 timestamp deltas, float64 pressure, tilt and azimuth columns. Little endian.

S3 changes to the structure JSON:

- **Style table.** `brushes` holds each distinct brush configuration once. A stroke stores `"brush": <index>` and, only when it differs, `"brushOverride": {"width": w}`. Width is the only per-stroke override, because strokes of one style commonly differ only in width (width scales with zoom). Any other difference gives the stroke its own table entry, so nothing is approximated. An inline brush object is still accepted on read.
- **Required features.** `requires` lists features a reader must understand. A reader that does not know a listed feature refuses the document with `UnsupportedFeature` instead of loading it partly. v1 writers write `[]`.
- **Per-block CRC** in the block table.

## Compatibility rules

| Situation | Behavior |
|---|---|
| Newer `formatVersion`, container version or block version | `UnsupportedFormatVersion`; the host shows it as unreadable and must not save over it (the example app refuses to open it and leaves the file unchanged, tested) |
| Unknown entry in `requires` | `UnsupportedFeature`; refused, not partly loaded (tested) |
| Unknown JSON members (document, layer, element) | Preserved in `extra` and written back (tested) |
| Unknown element type | Error with path and code `unknown-type`, never dropped silently (tested) |
| Older `formatVersion` | Migration chain `Map<int, Migration>` on the structure JSON before validation. No real migration exists yet; the mechanism is tested |
| Reserved flags set, column mode 3 | Error |
| Block table length past the end, lengths that do not add up, structure pointing at a missing block, damaged block | Error with path and code (`truncated`, `length-mismatch`, `bad-reference`, `block-checksum`), tested |
| Whole-file CRC mismatch | Error `checksum`. A host that trusts its storage may skip the whole-file CRC; each block is still checked on read unless `verifyBlocks: false` |

## Precision

Coordinates, pressure, tilt and azimuth are float64 and timestamps int64, all stored bit for bit. Tests compare `-0.0`, `5e-324`, `1.8e308`, float32-origin pressures and int64 extremes. Nothing is quantized, and float32 storage is not offered. The brush table stores the same doubles as before, so restyled strokes round-trip exactly (tested).

## Measurements

Windows 11, i5-12400F, Dart 3.13.2 AOT, best of 3 to 5. Synthetic data from `benchmark/gen.dart`: 10,000 strokes, 998,231 samples, mean 100 samples per stroke, full-entropy float64 coordinates, float32-origin pressure.

**Size and whole-document speed** (S3 after the style table, S2 values in brackets):

| | Size | Encode | Decode | gzip size (persistence layer, not the codec) |
|---|---|---|---|---|
| Canonical JSON | 78.1 MB (80.0) | 1,022 to 1,118 ms | 687 to 689 ms | 28.4 MB |
| SKCH container | **28.3 MB** (30.2) | 281 ms (189) | 292 to 300 ms (240) | 18.5 MB |
| Structure part of the container | **2,495 KB** (4,458) | | | |
| SSB blocks alone | 25.8 MB | 29 ms | 68 to 70 ms | 18.0 MB |

The style table cut the structure by 44 %, about 250 bytes per element instead of 445. Encode and decode became slower (189 to 281 ms, 240 to about 300 ms) because every block is now hashed (25.8 MB of CRC-32) and every stroke's style is keyed by encoding its brush. Both costs can be reduced (faster CRC, keying by object identity) if they matter; they do not change the format. With tilt and azimuth on every sample the container is 43.5 MB (19.1 MB gzipped); with grid-quantized coordinates (a best case, not a device claim) 28.3 MB and 8.9 MB gzipped.

**Opening versus decoding** (`open_bench.txt`, ms unless noted):

| Strokes (samples) | File | Open with file CRC | of which CRC / structure / table | Open without file CRC | One stroke, block CRC on / off | 900 strokes | All strokes | Whole document |
|---|---|---|---|---|---|---|---|---|
| 1,000 (99 k) | 2.8 MB | 10.0 | 9.0 / 1.9 / 0.0 | 1.5 | 15 / 7 us | 12.0 | 13.4 | 27.6 |
| 10,000 (998 k) | 28.3 MB | 103 | 86 / 19 / 0.1 | 19.4 | 31 / 32 us | 13.0 | 138 | 305 |
| 50,000 (1.5 M, 30 samples each) | 51.5 MB | 297 | 158 / 155 / 1.5 | 150 | 96 / 63 us | 3.9 | 218 | 740 |

Opening is dominated by the whole-file CRC and by parsing the structure JSON. Decoding one stroke is microseconds once open: the stroke-to-block index is built lazily on the first lookup, so `readStroke` is O(1). The S2 figure of about 100 us included a linear scan. At 50,000 strokes the structure JSON parse alone is 155 ms. That is the next thing to shrink if very large documents matter, for example with a compact binary structure. That would be a format change, so it is not done now.

**Updating one stroke without touching others.** `encodeDocumentParts` returns the structure and the blocks separately, and `assembleContainer` reproduces the container byte for byte (tested). After editing one stroke's samples in a 30-stroke document, 29 of 30 blocks are byte-identical. A host that kept the old blocks and stored only the new one assembles the identical container (tested). After a move, a recolor or adding a stroke (10,000-stroke document), the container needs a new structure (2.5 MB) plus 0 KB, 0 KB or 4 KB of new block bytes, while JSON rewrites 78 MB. The S3 integration therefore keeps the document as one aggregate (owner decision), and leaves room for a host to store blocks content-addressed later.

**Memory** (S2, unchanged by S3): loaded columnar +97 MB for 10,000 strokes, against +151 MB with one object per sample and +188 MB from JSON.

**Compression.** gzip on the container saves 35 % on realistic data (28.3 to 18.5 MB) for about 640 ms of compression time and 81 ms of decompression. On grid-quantized data it saves 69 %. **Not enabled.** It belongs to the persistence layer, and LifeFlow already compresses exports.

## Open before freezing

1. Re-run every number on real S Pen captures (device checklist step 7), especially compressibility and whether coordinates arrive quantized.
2. Contract review: the style-table override rule (width only), the `requires` mechanism, per-block CRC versus one hash, and whether block identity should be a content hash rather than an index.
3. Faster CRC and style keying if encode time matters on Android.
4. Structure size and parse time for very large documents.
5. Android decode timings.

## S4-3 update: container version 2 (not frozen)

- Version 2 is written only when a document has image assets. It has typed blocks: a 12-byte table entry (length, CRC-32, kind, reserved), with kind 1 for samples and 2 for asset.
- In version 2 the trailing CRC covers header, structure and block table only. Block contents are protected by their own CRCs, so one damaged image does not make the whole file unreadable.
- Documents without assets are still written as version 1, byte for byte as before. Readers read both versions.
- The structure gains an `assets` manifest, and frames gain `members`. Details are in ADR-0013 and ADR-0014.
