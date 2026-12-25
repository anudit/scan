<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Scan app icon">
</p>

<h1 align="center">Scan</h1>

<p align="center">A fast, native, read-only macOS viewer for Parquet, CSV, TSV, JSON, JSONL/NDJSON, GeoJSON, Excel, SQLite and DuckDB files.</p>

<p align="center">
  <img src="docs/scan.png" width="512" height="auto" alt="Scan app screenshot">
</p>

Scan opens these files:

| Format | Extensions |
|---|---|
| Delimited text | `.csv`, `.tsv`, `.tab`, `.psv` (pipe), `.txt` and `.dat` (delimiter detected) |
| JSON | `.json` (an array of objects, one object per line, or a single object), `.jsonl`, `.ndjson` |
| GeoJSON | `.geojson`: one row per feature, properties as columns, geometry as JSON |
| Compressed text | any of the above with `.gz` or `.zst`/`.zstd`, such as `.csv.zst` or `.jsonl.gz` |
| Parquet | `.parquet`, `.parq`, `.pq` |
| Excel | `.xlsx`: each sheet is listed as a table |
| Databases | SQLite (`.sqlite`, `.sqlite3`, `.db`, `.db3`, `.s3db`, `.sl3`) and DuckDB (`.duckdb`, `.ddb`). A database is identified by its header, so a `.db` file can be either. |
| Folders | a folder of Parquet, CSV/TSV or JSON Lines files opens as one table, matched recursively. Files with different columns are combined by name, and Hive-partitioned folders such as `year=2024/` become columns. |

It can also preview remote Parquet files from HTTPS URLs, such as Hugging Face datasets, and from Amazon S3, Google Cloud Storage and Cloudflare R2, without downloading the whole file, and open other remote files by downloading them. In JSON and JSONL files, fields become columns with automatically inferred types, and the inspector shows JSON cells as a tree you can expand.

Large JSON Lines files (32 MB and up, uncompressed) open without being imported. Scan records where each line starts, infers column types from about 7,000 rows spread through the file, and reads a page by seeking to its lines. A 1.7 GB, 634,000-row file opens in about half a second, and filters and sorts parse only the columns they use. A column type that the sample did not show, such as a number that is text in one late row, can fail a page that contains it. Smaller and compressed files are still inferred from every row.

Excel column types come from each sheet's first data row. If a later cell does not match, the sheet is read with every column as text so that no value is lost. Rows below blank rows are kept. Legacy `.xls` files are not supported. It uses DuckDB for queries and a custom AppKit grid for large files, so a 4 GB Parquet file paints its first rows in well under half a second. Files are never modified.

- **Filter, sort and group** with DuckDB `WHERE` expressions, multi-column sorts and group-bys.
- **SQL panel** (⌘J): a collapsible, resizable panel at the bottom with three modes. *Filter* applies a `WHERE` expression to the table, *SQL* runs a read-only `SELECT` against `scan_data` and shows the rows in the main view in place of the table, and *Ask* turns a question into SQL, then shows that query and its output in the SQL view to edit and run again. Every filter, query and question is kept in a searchable history.
- **Click a value to filter**: right-click a cell for Only, Exclude, Greater Than, Less Than, Contains or Exclude NULL. Each choice is added to the current filter with AND.
- **Column profiles**: the inspector's Profile tab shows a column's row, NULL and distinct counts, its min, max and mean, a histogram, and its most common values. Click a bar or a value to filter to it. Numeric headers show a small distribution chart, and the arrow beside each column in the sidebar lists its top values.
- **Heatmaps** color a numeric column from green at its minimum to red at its maximum.
- **Saved views**: each file remembers its filter, sorts, hidden and reordered columns, column widths and heatmaps. **Reset View** (the curved arrow in the toolbar) forgets them.
- **Quick Look**: press space on a file in Finder to see its first 10 rows.
- **Ask**: in the SQL panel, type a question and Scan turns it plus the file's schema into a read-only DuckDB query. It uses Apple's on-device Foundation Models framework, so it needs macOS 26 or later with Apple Intelligence available.
- **Export** the current filtered and sorted view as a new CSV, JSON, JSON Lines or Parquet file.
- **Light and dark** appearance, or follow the system, from **Settings → Appearance**.
- **CLI**: `scan file.parquet` opens a file from the terminal, `scan path/to/folder` opens a folder of files as one table, and `scan https://…/file.parquet` or `scan s3://bucket/key.parquet` opens a remote one.

## Remote files

Open a Parquet file directly from HTTPS without downloading it first with **File → Open URL…** (⇧⌘O), or from the CLI:

```sh
dist/bin/scan 'https://huggingface.co/datasets/org/name/resolve/main/file.parquet'
```

Hugging Face `/blob/` links are rewritten to `/resolve/` automatically. Scan reads the Parquet footer and only the row groups needed to paint the visible pages, using HTTP range requests. Downloaded ranges are kept in a sparse cache file at `~/Library/Caches/dev.scan.app/RemoteParquet`, which is capped at 5 GB and evicts the least recently used files first. Reopening a remote file therefore fetches only what is still missing. To open gated or private repositories, save a token in **Settings → Hugging Face** (kept in the login keychain), or set `HF_TOKEN` (or `HUGGING_FACE_HUB_TOKEN` / `HUGGINGFACE_TOKEN`) when launching Scan from a terminal.

Actions that need every row — applying a filter, sorting, grouping, exporting, or Ask — download the remaining row groups first. The status bar shows how much of the remote file is cached. For Parquet, the server must support HTTP range requests.

Other remote files, such as CSV, JSON Lines or Excel, are downloaded in full into the same cache each time they are opened, then read like local files. Remote files are not watched for changes.

### Cloud storage

`s3://bucket/key`, `gs://bucket/key` and `r2://bucket/key` URLs work wherever an HTTPS URL does, through the same range reader and cache. Requests are signed with AWS Signature Version 4. Public buckets need no keys. For private ones, add keys in **Settings → Cloud Storage** (kept in the login keychain), or set environment variables, which take precedence:

| Provider | Variables | Notes |
| --- | --- | --- |
| Amazon S3 | `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, optional `AWS_SESSION_TOKEN`, `AWS_REGION`, `AWS_ENDPOINT_URL` | The bucket's region is found automatically. An endpoint points Scan at an S3-compatible server such as MinIO. |
| Google Cloud Storage | `GCS_ACCESS_KEY_ID`, `GCS_SECRET_ACCESS_KEY` | HMAC keys from Cloud Storage → Settings → Interoperability. |
| Cloudflare R2 | `R2_ACCOUNT_ID`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY` | Keys from an R2 API token with read access. |

Scan does not read `~/.aws/credentials`.

## Download and install

Download [Scan v1.3.0 for Apple Silicon Macs](https://github.com/anudit/scan/releases/tag/v1.3.0). Requires macOS 14 or later. Intel Macs are not supported by this release.

Open the `.dmg` and drag **Scan.app** to **Applications**, or extract the `.zip` and move **Scan.app** there. The ZIP also includes the optional `bin/scan` command, which you can copy to a directory on your `PATH` after installing the app.

This release is ad hoc signed and is not notarized. If macOS blocks the first launch, open **System Settings → Privacy & Security → Open Anyway** after trying to open Scan, then confirm. See [Apple's instructions](https://support.apple.com/en-us/102445).

Use **File → Open…**, drop a supported file or folder onto Scan, or choose **Open With → Scan** in Finder. Set it as the default viewer with **Get Info → Open with → Scan → Change All…**. The Ask feature additionally requires macOS 26 or later with Apple Intelligence available.

## Build

Requires an Apple Silicon Mac running macOS 14 or later, Xcode with the macOS SDK, Python 3, CMake and Ninja. Install the additional build tools with `brew install cmake ninja` if needed.

```sh
scripts/build.sh
open dist/Scan.app
dist/bin/scan /path/to/file.parquet
```

On first use the build downloads DuckDB 2.0.1 archives and matching source, and checks their SHA-256 hashes. It builds a tailored library containing JSON, Parquet, Excel, core SQL functions and ICU, with autocomplete omitted. The Parquet extension is compiled from source with `scripts/patches/v2.0.1/duckdb-parquet-page-seek.patch`, which lets deep row jumps in list columns seek past whole pages instead of decoding them. Scan also sets `disable_parquet_prefetching`, because DuckDB 2.0 prefetches local Parquet by default and that added about 40 ms to every page. The Excel extension is fetched at the commit DuckDB 2.0.1 pins and compiled from source against a static build of minizip-ng 4.0.7 (checksum-verified) and the system's expat and zlib, which adds about 0.4 MiB. The app bundle includes the Quick Look preview extension, and `scripts/build.sh` registers it with Launch Services.

Create downloadable release archives after building with `scripts/package-release.sh`. The v1.3.0 app occupies approximately 51 MiB on disk; the archives are compressed.

Run the engine and query tests with:

```sh
swift test --disable-sandbox --build-system native
```

To exercise the remote reader against a real server, set `SCAN_REMOTE_URL` to a public Parquet URL:

```sh
SCAN_REMOTE_URL='https://huggingface.co/…/file.parquet' swift test --disable-sandbox --build-system native --filter testLiveRemoteURL
```

## Benchmarks: Scan versus Tad 0.14

Scan 1.4.1 against Tad 0.14.0, medians of three runs on the same M2 Max, 64 GB Mac running macOS 27.0.1. The test files are a 527 MB Parquet file (`hackathon_people_github.parquet`), a 112 MB CSV (a Tranco domain ranking) and Tad's bundled `movie_metadata.csv`. Memory is the total process-tree physical footprint reported by `top`. "CPU quiescence" is the time until total CPU stays under 5% for 3 s. The raw runs are saved as JSON in [`bench/results/2026-11/`](bench/results/2026-11/).

| Test | Tad | DuckDB UI | Scan |
|---|---:|---:|---:|
| App bundle on disk | 704 MB | n/a | 53 MB |
| 527 MB Parquet: first painted rows | not measurable | not measured | 0.52 s |
| 527 MB Parquet: CPU quiescence | 20.5 s | 8.9 s | 4.4 s |
| 527 MB Parquet: CPU time to load | 19.9 CPU-s | 1.63 CPU-s | 0.35 CPU-s |
| 527 MB Parquet: peak / idle memory | 564 / 168 MB | 486 / 317 MB | 285 / 133 MB |
| 112 MB CSV: CPU quiescence | 17.3 s | not measured | 4.4 s |
| 112 MB CSV: peak / idle memory | 548 / 177 MB | not measured | 328 / 185 MB |
| Small CSV: CPU quiescence | 18.4 s | not measured | 5.5 s |
| Small CSV: peak / idle memory | 476 / 119 MB | not measured | 163 / 54 MB |
| Idle CPU | 0.1–0.3% | 3.9–21% | 0.01–0.12% |
| 1.7 GB JSONL: first painted rows / CPU quiescence | not supported | not measured | 2.9 s / 6.6 s |
| Scroll stress, 527 MB Parquet: CPU time | 3.9 CPU-s | not measured | 10.4 CPU-s |
| Scroll stress, 527 MB Parquet: peak memory | 598 MB | not measured | 479 MB |
| Process count | 4 | 12 | 1 |

Notes:

- DuckDB UI is v1.5.6 (measured before the 2.0.1 upgrade) (`duckdb -ui`, the same DuckDB version Scan bundles). It is a web page, so I measured its server plus a fresh-profile Chrome app window with the Parquet file attached as a view ([`bench/duckdb_ui_launch.sh`](bench/duckdb_ui_launch.sh)). That is a lower bound: no query was run and no rows were painted. Its idle CPU varied from 3.9% to 21% across runs because the page keeps running.
- Tad does not open JSONL, and it has no startup marker, so its first-rows time is not measured.
- Tad ships as an x86_64 binary, so it runs under Rosetta on Apple silicon. Its roughly 17–21 s of startup CPU appears for every file, including the small CSV, so that cost is fixed and does not scale with file size.
- The scroll stress test posts 60 Hz scroll-wheel events (40 lines per tick) for 10 s. Scan uses more CPU than Tad on this test; I haven't profiled why.

## License

Scan is released under the [MIT License](LICENSE). It bundles [DuckDB](https://duckdb.org), which is also [MIT-licensed](https://github.com/duckdb/duckdb/blob/v2.0.1/LICENSE). The app includes a copy at `Contents/Resources/DuckDB-LICENSE`, along with the licenses of the DuckDB Excel extension (MIT) and minizip-ng (zlib) in the same folder.
