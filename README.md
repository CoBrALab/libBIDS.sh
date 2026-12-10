# libBIDS.sh

A single-file Bash library for parsing and processing BIDS (Brain Imaging Data Structure) datasets into TSV tables, supporting Unix pipelines, filtering, column extraction, row iteration, custom entities, and BIDS Inheritance Principle JSON sidecar resolution.

Pattern matching is permissive with respect to the BIDS specification: it may match files that do not pass strict BIDS validation.

## Features

- Converts BIDS raw and derivatives datasets into flat 43-column TSV tables
- Supports both string-argument pipelines and standard Unix stdin pipes (`|` and `-`)
- Extracts BIDS entities from filenames (`libBIDSsh_parse_filename`)
- Filters rows by AWK extended regex (`-r`) or exact fixed string (`-e`), selects columns, and drops `NA` rows or columns
- Iterates rows into associative arrays with version sort, `--no-sort`, `--reverse`, and zero-copy `--var` mode
- Resolves exact and inherited JSON sidecars (`--inherit`, `libBIDSsh_json_resolve_sidecars`, `libBIDSsh_json_load_inherited`)
- Sourcing-safe: never mutates caller `set` options, `shopt` options, `IFS`, or unprefixed globals

## Requirements

- **Bash ≥ 4.3** (associative arrays, `readarray`, `declare -n`)
- **POSIX `awk`** (`gawk`, `mawk`, or BSD `original-awk`/`nawk`)
- **`find`** (supporting `-L`, `-mindepth`, `-print0`) and **`sort`** (GNU `sort -z` / `--version-sort`, BSD/macOS `sort -V` / `gsort`, or automatic portable fallback)
- **Standard POSIX utilities:** `cat`, `readlink`, `dirname`
- **Optional: `jq`** — required only for `libBIDSsh_json_to_associative_array`, `libBIDSsh_json_load_inherited`, custom entity loading when custom `.json` files exist, and `generate_entity_patterns.sh`

macOS users: Apple's default Bash (3.2) is too old. Install Bash ≥ 4.3 (for example via Homebrew).

See: https://apple.stackexchange.com/questions/193411/update-bash-to-version-4-0-on-osx

## Testing

The test datasets come from the [bids-examples](https://github.com/bids-standard/bids-examples) repository, pinned as a git submodule at `bids-examples/`. Clone with the submodule and run the unit test suite from any directory:

```bash
git clone --recurse-submodules https://github.com/CoBrALab/libBIDS.sh
cd libBIDS.sh
./test_libBIDS.sh
```

Each failed assertion or command fails its test. If `bids-examples/` is missing, the suite stops and tells you to run `git submodule update --init`. Tests that need `jq` are skipped if `jq` is absent.

GitHub Actions (`.github/workflows/tests.yml`) runs:
- Unit tests (asserting `Skipped: 0` when `jq` is installed) and full `bids-examples/` parsing + downstream `link_json -> drop_na_columns` checks across Bash (`system`, `4.3`) × AWK (`gawk`, `mawk`, `original-awk`, `gawk --posix`)
- A dedicated `test-no-jq` job verifying zero-dependency core functionality without `jq`
- A `lint` job running `shellcheck -S warning`, validating `custom/custom_entities.json.tpl` with `jq`, and smoke-testing `generate_entity_patterns.sh`

Bash 4.3 is the minimum supported version. Before Bash 4.4, `"${arr[@]}"` on an empty array raises an `unbound variable` error under `set -u`. If you have a Bash 4.3 binary, test with `/path/to/bash-4.3 ./test_libBIDS.sh`.

## Usage

### Sourcing the Library

```bash
source libBIDS.sh
```

Sourcing `libBIDS.sh` is safe in interactive shells and non-strict scripts:
- Does **not** enable `set -euo pipefail` in the caller's shell (strict mode is enabled only during direct CLI execution).
- Preserves caller `shopt` settings (`extglob`, `nullglob`, `failglob`, `nocasematch`) and `IFS`.
- On Bash < 4.3, prints an error to stderr and returns `1` when sourced (exits `1` when run directly).
- Re-sourcing preserves active `libBIDSsh_table_iterator` state.

### Command-Line Execution

Run directly to parse a dataset and print its TSV table to stdout:

```bash
./libBIDS.sh [OPTIONS] [--] <bids_dataset_dir>
```

**Options:**
- `--bidsignore`: Honor the dataset's `.bidsignore` (default)
- `--no-bidsignore`: Do not honor `.bidsignore` or built-in default ignores
- `--default-ignores`: Apply built-in default ignores (default)
- `--no-default-ignores`: Honor `.bidsignore` but skip built-in default ignores
- `--custom-entities <dir>`: Directory of custom entity JSON files (overrides `LIBBIDSSH_CUSTOM_DIR` and `<script_dir>/custom`)
- `-h`, `--help`: Show usage on stdout and exit `0` (processed in option order, so an unknown flag before `--help` exits `1`)
- `--`: End of options (use for a directory path starting with `-`)

With no arguments, `./libBIDS.sh` writes `Error: missing BIDS dataset directory` and usage to stderr and exits `1`.

### Uniform Pipeline & Stdin Convention

All TSV table functions accept input in three equivalent ways:
1. As a string argument: `libBIDSsh_table_filter "$table" -e "suffix:bold"`
2. Via explicit `-` from stdin: `printf '%s\n' "$table" | libBIDSsh_table_filter - -e "suffix:bold"`
3. Via piped stdin when omitted: `libBIDSsh_parse_bids_to_table ds | libBIDSsh_table_filter -e "suffix:bold"`

When stdin is a terminal and no table argument is given, functions print an `Error:` message to stderr and return `1`.

Table-operating functions share a uniform `libBIDSsh_table_*` naming convention while preserving all original names as backwards-compatible aliases:

| Uniform Name | Legacy Name |
|--------------|-------------|
| `libBIDSsh_table_filter` | *(same)* |
| `libBIDSsh_table_drop_na_columns` | `libBIDSsh_drop_na_columns` |
| `libBIDSsh_table_link_json` | `libBIDSsh_extension_json_rows_to_column_json_path` |
| `libBIDSsh_table_apply_bidsignore` | `libBIDSsh_apply_bidsignore` |
| `libBIDSsh_table_row_count` | *(new)* |
| `libBIDSsh_table_columns` | *(new)* |
| `libBIDSsh_table_column_to_array` | *(same)* |
| `libBIDSsh_table_iterator` | *(same)* |
| `libBIDSsh_table_iterator_reset` | *(new)* |

**Column Resolution Rule:** Across all table functions (including `libBIDSsh_table_iterator`), column lookup is case-sensitive, checks exact header names first, falls back to 1-based numeric indices (`1..NF`), and selects the first column on duplicate header names. Every public function supports `-h` / `--help`.

## Core Functions

### `libBIDSsh_parse_bids_to_table`

Parses a BIDS directory tree, extracts entities, and outputs a TSV table.

```bash
table_data=$(libBIDSsh_parse_bids_to_table [OPTIONS] [--] "bids-examples/ds001")
```

**Options:** Same as CLI (`--bidsignore`, `--no-bidsignore`, `--default-ignores`, `--no-default-ignores`, `--custom-entities <dir>`, `-h`/`--help`, `--`).

**Which files are in the table:**

- `<anything>_<suffix><extension>` where `<suffix>` and `<extension>` are in the BIDS schema or supported BIDS-Derivatives additions (permissive entity matching).
- Suffix-only inheritance sidecars at any level (e.g. `T1w.json`, `bold.json`, `events.json`).
- Core and tabular files at the dataset root or at a `derivatives/<pipeline>/` root: `dataset_description.json` (at any level), `genetic_info.json`, `participants.{tsv,json}`, `samples.{tsv,json}`, and `phenotype/<name>.{tsv,json}` (`datatype=phenotype`).
- Directory-type recordings emitted as single rows with their internal files pruned: `.ds`, `.mefd`, `.ome.zarr`, and BTI/4D MEG directories (`*_meg/` under `meg/`, with `extension=NA`).
- MEG `*_headshape.*` files with any extension.
- BIDS-Derivatives outputs: `*_timeseries.{tsv,json}`, `*_xfm.{txt,h5}`, `*.surf.gii` (`pial`, `inflated`, `midthickness`, `smoothwm`, `sphere`, `white`), `*_boldref.*`, `*_mixing.tsv`, and `*_AROMAnoiseICs.csv`.
- Non-recording directories are excluded (`! -type d`), while broken symlinks (e.g. unretrieved DataLad/git-annex files) are kept.
- Other documentation root files (`README`, `CHANGES`, `LICENSE`, `CITATION.cff`) are not rows.
- Symbolic links to directories are followed (`find -L`); link loops are reported by `find` on stderr and not followed.
- Rows are sorted by path in locale collation order.

**Output columns (43 standard columns):**

Columns use full BIDS entity **names** (e.g. `subject`), not short filename **keys** (`sub`):

- `derivatives`: Innermost pipeline name under `derivatives/<pipeline>/`, else `NA` (computed relative to the dataset root).
- `datatype`: BIDS datatype parent directory (`anat`, `func`, `dwi`, ..., `phenotype`), else `NA` (dataset and `derivatives/<pipeline>/` roots have `datatype=NA`).
- 35 BIDS schema entity columns (`subject`, `template`, `session`, `cohort`, `sample`, `task`, `tracksys`, `acquisition`, ..., `description`) + 3 derivative entity columns (`from`, `to`, `mode`), followed by any loaded custom entities. Values store the full `<key>-<label>` token (e.g. `sub-01`, `run-1`).
- `suffix`: File suffix (`bold`, `T1w`, `dwi`, ...), or full stem for core/table files (`dataset_description`, `genetic_info`, `participants`, `samples`, or phenotype table name).
- `extension`: File extension without leading dot (`nii.gz`, `json`, `func.gii`, `surf.gii`), or `NA` for extensionless files (such as BTI/4D `*_meg` directories).
- `path`: File path (preserving the input root spelling).

TSV values are not escaped; paths containing literal tabs or newlines break TSV structure.

### `libBIDSsh_parse_filename`

Parses a single BIDS file path into components inside a `declare -A` associative array (`_libBIDSsh_parse_filename` is kept as a backwards-compatible alias).

```bash
declare -A file_info=()
libBIDSsh_parse_filename "sub-01_task-rest_bold.nii.gz" file_info
libBIDSsh_parse_filename "/data/ds/sub-01/anat/sub-01_T1w.nii.gz" file_info "/data/ds"
```

**Populated keys:**
- BIDS entities keyed by short entity key (`sub`, `ses`, `task`, `acq`, `from`, `to`, `mode`, ...) with `<key>-<label>` values
- `suffix`, `extension` (`NA` when extensionless), `datatype`, `derivatives`, `path`, `_key_order` (space-separated key order)

Requires a valid `declare -A` target name (not starting with `_libbidssh_pf_`) and leaves non-associative caller variables untouched on error.

## Filtering, Inspection, and Subsetting

### `libBIDSsh_table_filter`

Filters table rows and selects columns.

```bash
libBIDSsh_table_filter [table_data|-] [OPTIONS]
```

**Options:**
- `-c, --columns <col1,col2,...>`: Select columns by name or 1-based index in order (non-empty; repeated flags append)
- `-r, --row-filter <col:regex>`: Keep rows where `col` matches unanchored AWK extended regex (split at first `:`)
- `-e, --equals <col:value>`: Keep rows where `col` equals fixed string `value` exactly (no regex metacharacter interpretation; split at first `:`)
- `-v, --invert`: Keep rows that do **not** match all combined `-r` / `-e` filters
- `-d, --drop-na <col1,col2,...>`: Drop rows where any listed column equals `NA` (non-empty; repeated flags append)
- `-h, --help`: Show usage and return `0`
- `--`: End of options

Multiple `-r` and `-e` filters combine with AND. Empty lines after the header are skipped. Unknown columns, out-of-range indices, empty `-c`/`-d` lists, multiline filter args, or unknown flags write an error to stderr and return `1`.

```bash
# Exact match on subject and path with regex metacharacters
libBIDSsh_table_filter "$table_data" -e "subject:sub-01" -e "extension:nii.gz"

# Regex match for runs 1-3 and keep selected columns
libBIDSsh_table_filter "$table_data" -r "task:(rest|motor)" -r "run:^run-0?[1-3]$" -c "subject,run,path"

# Remove bold rows (exact complement)
libBIDSsh_table_filter "$table_data" -e "suffix:bold" --invert
```

### `libBIDSsh_table_drop_na_columns` (`libBIDSsh_drop_na_columns`)

Removes columns whose data rows are all `NA`. Header-only tables stay unchanged; empty input or tables where every column is `NA` produce empty output.

```bash
cleaned=$(libBIDSsh_table_drop_na_columns "$table_data")
# Or via pipe:
cleaned=$(libBIDSsh_parse_bids_to_table "bids-examples/ds001" | libBIDSsh_table_drop_na_columns)
```

### `libBIDSsh_table_row_count`

Prints the number of non-empty data rows (excluding the header; `0` for empty or header-only input).

```bash
n=$(libBIDSsh_table_row_count "$table_data")
n=$(libBIDSsh_parse_bids_to_table "bids-examples/ds001" | libBIDSsh_table_row_count)
```

### `libBIDSsh_table_columns`

Prints header column names one per line, or tests column existence with `--has`.

```bash
libBIDSsh_table_columns "$table_data"
if libBIDSsh_table_columns --has "json_path" "$table_data"; then
  echo "json_path column is present"
fi
```

## `.bidsignore` Support

`libBIDSsh_parse_bids_to_table` honors a dataset's root-level `.bidsignore` and built-in default ignores by default.

**Built-in default ignores:** `/sourcedata/`, `/code/`, `/stimuli/`, `/log/`, `/doc/`, `/logs/`, `/docs/`, `.**`, and `!/.bidsignore`. Root-anchored directory patterns do not exclude directories of the same name nested inside `derivatives/<pipeline>/` or `sub-*/`. `derivatives/` is intentionally not ignored.

**Discovery pruning & dot-directory negation:** When default ignores are active and `.bidsignore` contains no user `!` negation rule, `find` prunes `.*` and default opaque top-level directories directly for speed. When `--no-bidsignore`, `--no-default-ignores`, or any user `!` negation rule is present, `find` traverses them so negations such as `!.hidden/sub-01_T1w.nii.gz` work consistently in both `libBIDSsh_parse_bids_to_table` and `libBIDSsh_table_apply_bidsignore`.

**Supported gitignore syntax:** `#` comments, `\#`/`\!` escapes, `*`/`?` (do not cross `/`), whole-segment `**`, `[...]` bracket expressions (including POSIX classes `[:digit:]`, escaped `\]`, and negated `[!...]` excluding `/`), `\`-escapes, escaped trailing whitespace (`\ ` with even/odd backslash counting), leading/embedded `/` root anchoring, trailing `/` directory-only matching (including directory recordings such as `*.ds/`), and `!` negation (last match wins).

### `libBIDSsh_table_apply_bidsignore` (`libBIDSsh_apply_bidsignore`)

Drops rows excluded by a dataset's `.bidsignore` (and built-in defaults) from an existing TSV table.

```bash
filtered=$(libBIDSsh_table_apply_bidsignore [table_data|-] <bidspath> [--default-ignores|--no-default-ignores])
```

Validates that `<bidspath>` is an existing directory, skips trailing blank lines, and handles mixed relative/absolute root spellings and symlinked subdirectories inside the dataset (`pwd -L` before `pwd -P`). Rows outside `<bidspath>` are kept with a warning to stderr.

## JSON Processing & BIDS Inheritance Principle

### `libBIDSsh_table_link_json` (`libBIDSsh_extension_json_rows_to_column_json_path`)

Folds JSON sidecar rows into a `json_path` column.

```bash
linked=$(libBIDSsh_table_link_json [--inherit] [table_data|-])
```

- **Default (exact stem):** Matches JSON files by exact directory + filename stem (`path` minus `.<extension>`). Nested derivatives, unrecognized entities, shared DWI sidecars (`nii.gz`/`bval`/`bvec`), and pre-filtered tables never collide.
- **`--inherit`:** Resolves the most-specific applicable JSON sidecar per the BIDS Inheritance Principle within the same dataset or derivative pipeline (exact stem > deepest ancestor directory > most matching entities).
- Matched JSON rows are dropped; unmatched JSON rows remain with their own path in `json_path`; data files without a sidecar get `NA`. Idempotent if `json_path` already exists.

### `libBIDSsh_json_resolve_sidecars`

Populates an indexed array with all applicable JSON sidecars for a file under `bids_root` (respecting derivative pipeline boundaries), ordered from shallowest/least-specific to deepest/most-specific. Requires no `jq`.

```bash
declare -a sidecars=()
libBIDSsh_json_resolve_sidecars "bids-examples/volume_timing/sub-01/func/sub-01_task-rest_acq-dense_bold.nii.gz" \
  "bids-examples/volume_timing" sidecars
```

Rejects `declare -A` targets without mutating them and rejects reserved prefix `_libbidssh_jrs_`.

### `libBIDSsh_json_load_inherited`

Resolves all applicable JSON sidecars via `libBIDSsh_json_resolve_sidecars` and merges them root-to-leaf with `jq` (deeper/more-specific keys override shallower keys) into a `declare -A` associative array using the same type-prefixed value format as `libBIDSsh_json_to_associative_array`.

```bash
declare -A sidecar=()
libBIDSsh_json_load_inherited "bids-examples/volume_timing/sub-01/func/sub-01_task-rest_acq-dense_bold.nii.gz" \
  "bids-examples/volume_timing" sidecar
echo "Task: ${sidecar[TaskName]:-NA}, TR: ${sidecar[RepetitionTime]:-NA}"
```

### `libBIDSsh_json_to_associative_array`

Parses a single JSON object file into a `declare -A` associative array with type-prefixed values (no temp files).

```bash
declare -A json_data=()
libBIDSsh_json_to_associative_array "file.json" json_data
```

- Requires `jq` and an existing `declare -A` target (validates target type before mutating; rejects reserved prefix `_libbidssh_j2a_`).
- Clears the target array on valid empty objects (`{}` -> returns `0`, 0 keys) and on parse errors.
- Returns `1` with an error to stderr if `jq` is missing, the file is missing/0-byte empty/malformed/multi-document JSONL, or the top-level value is not an object.
- Value formats: `string:...`, `number:...`, `boolean:...`, `null:null`, `object:{...}`, `array:a,b,c` (lossy comma-joined; `null` items are empty; nested arrays/objects are JSON text). Empty keys are skipped with a warning; embedded `\u0000` bytes are stripped.

## Column Extraction

### `libBIDSsh_table_column_to_array`

Extracts a TSV column into a Bash indexed array.

```bash
declare -a subjects=()
libBIDSsh_table_column_to_array [table_data|-] <column> <array_ref> [unique] [exclude_NA]
```

- `column`: Header name (checked first) or 1-based index.
- `array_ref`: Valid identifier name of an indexed array (rejects `declare -A` without mutating; rejects reserved prefix `_libbidssh_c2a_`).
- `unique` / `exclude_NA`: Strictly `'true'` or `'false'` (defaults: `'true'`); invalid strings return `1`.
- Supports stdin via `-` or piped/redirected stdin (`< <(...)`) with 2–4 args.

```bash
declare -a subjects=()
libBIDSsh_table_column_to_array "$table_data" "subject" subjects true true
echo "Unique subjects: ${subjects[@]+"${subjects[@]}"}"

declare -a all_runs=()
libBIDSsh_table_column_to_array "$table_data" "run" all_runs false false
echo "All runs: ${all_runs[@]+"${all_runs[@]}"}"
```

## Row Iteration

### `libBIDSsh_table_iterator` & `libBIDSsh_table_iterator_reset`

Iterates table rows into a `declare -A` associative array, one row per call.

```bash
declare -A row=()
while libBIDSsh_table_iterator --var table_data row "subject" "session" "run"; do
  echo "${row[subject]} ${row[path]}"
done
```

**Forms & Options:**
- `libBIDSsh_table_iterator <table_data> <arr_ref> [OPTIONS] [sort_columns...]`
- `libBIDSsh_table_iterator --var <table_var> <arr_ref> [OPTIONS] [sort_columns...]`
- `-r, --reverse`: Reverse row order
- `--no-sort`: Preserve original table order (cannot combine with sort columns; works with `-r`/`--reverse`)
- `--var <table_var>`: Pass table by variable name to avoid per-row argument copying while keeping exact byte-for-byte change detection under `LC_ALL=C` (rejects same name as `arr_ref`, `declare -A`, or reserved prefixes with exit `2`; unset variable returns `1`)
- `-h, --help`, `--`: Usage / end of options

Sort columns accept header names (first match wins) or 1-based numeric indices. Without `--no-sort`, rows are sorted with portable version sort (`sort --version-sort` → `sort -V` → `gsort --version-sort` → `sort`).

**Exit codes:**
- `0`: Next row loaded into `arr_ref` (or `--help` succeeded)
- `1`: Normal end of iteration (EOF, empty table, or header-only table); `arr_ref` is cleared
- `2`: Error (missing/invalid/non-associative array, reserved `_lbit_` prefix, unknown flag, `--no-sort` with sort columns, unknown sort column, or `sort` failure); `arr_ref` is cleared (non-associative variables are never mutated)

**State & Cleanup:**
Cached rows and cursors are stored in internal `_LIBBIDSSH_ITER_*` arrays keyed by the array name (`arr_ref` holds column keys only). After normal completion, state is cleared automatically. After a `break`, call `libBIDSsh_table_iterator_reset row` to release saved memory and restart from row 0 (emptying `row=()`, passing a different table/sort spec, or calling with `""` also restarts). Nested loops must use distinct array names.

## Complete Examples

### Piped Dataset Processing & Inherited Metadata

```bash
#!/usr/bin/env bash
set -euo pipefail
source libBIDS.sh

bids_path="bids-examples/volume_timing"

# Build a filtered, linked table with standard Unix pipes
func_table=$(
  libBIDSsh_parse_bids_to_table "$bids_path" \
    | libBIDSsh_table_link_json --inherit \
    | libBIDSsh_table_drop_na_columns \
    | libBIDSsh_table_filter -e "datatype:func" -e "suffix:bold" -e "extension:nii.gz"
)

echo "Matched BOLD files: $(libBIDSsh_table_row_count "$func_table")"

declare -a subjects=()
libBIDSsh_table_column_to_array "$func_table" "subject" subjects
echo "Subjects: ${subjects[@]+"${subjects[@]}"}"

declare -A row=()
while libBIDSsh_table_iterator --var func_table row "subject" "task" "acquisition"; do
  echo "Processing: ${row[path]}"
  declare -A meta=()
  libBIDSsh_json_load_inherited "${row[path]}" "$bids_path" meta
  echo "  Task: ${meta[TaskName]:-NA}, TR: ${meta[RepetitionTime]:-NA}"
done
```

## Customization

### Adding Non-BIDS Custom Entities

Define custom entities in JSON file(s) with an `"entities"` array. Directory lookup precedence:
1. `--custom-entities <dir>` flag on `libBIDSsh_parse_bids_to_table` / `./libBIDS.sh`
2. `LIBBIDSSH_CUSTOM_DIR` environment variable
3. `<real_script_dir>/custom` next to the real `libBIDS.sh` file (symlinks resolved)

If an explicit directory (`--custom-entities` or `LIBBIDSSH_CUSTOM_DIR`) does not exist, the parser returns `1`.

Each object requires:
- `key`: Short filename token matching `^[a-zA-Z0-9]+$`
- `name`: Table column header matching `^[a-zA-Z0-9_]+$`
- *(optional legacy)* `pattern`: Accepted if present, ignored during matching

```json
{
  "entities": [
    {
      "key": "bp",
      "name": "bodypart"
    }
  ]
}
```

See `custom/custom_entities.json.tpl` for the template (copy to `custom/custom_entities.json` or pass `--custom-entities <dir>`).

Keys or names that collide with standard entities, derivative entities, fixed/reserved columns (`derivatives`, `datatype`, `suffix`, `extension`, `path`, `json_path`, `_key_order`), or earlier custom entities—or fail identifier validation—are skipped with a warning to stderr. Invalid JSON or a non-array `.entities` field returns `1`.

## Notes

- Table functions accept TSV strings, `-`, or piped stdin
- `NA` represents missing BIDS entities and extensionless file extensions
- Pattern matching is permissive and does not replace `bids-validator`
- `jq` is optional and needed only for JSON object loading and custom entity files
- Use `libBIDSsh_table_iterator --var <var_name>` to avoid per-row argument copying on large datasets
