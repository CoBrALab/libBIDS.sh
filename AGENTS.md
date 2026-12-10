# Repository Guidelines

> This file is the single source of guidance for AI assistants (Claude Code, etc.)
> working in this repository. `CLAUDE.md` is a symlink to this file.

## Project Overview

libBIDS.sh is a single-file Bash library (≥ 4.3, ~3260 lines) for parsing BIDS
(Brain Imaging Data Structure) datasets into **TSV** (tab-separated) tables. It
provides filtering, inspection, column extraction, row iteration, `.bidsignore`
handling, and JSON sidecar / BIDS Inheritance Principle processing for
neuroimaging data.

**Key characteristics:**
- Single-file Bash library, sourcing-safe (does not enable `set -euo pipefail` or
  mutate caller `shopt` / `IFS` / unprefixed globals when sourced)
- Dual pipeline interface: all TSV functions accept a string argument, `-`, or
  piped stdin (`|`), with uniform `libBIDSsh_table_*` names and backwards-compatible
  legacy aliases
- POSIX AWK data processing (runs on `gawk`, `mawk`, BSD `original-awk`, and
  `gawk --posix`)
- Extensible custom entity support via JSON configurations (`--custom-entities`,
  `LIBBIDSSH_CUSTOM_DIR`, or `custom/*.json`)
- Zero-dependency core (`jq` optional, needed only for JSON object loading,
  inherited JSON merging, custom entity files, and `generate_entity_patterns.sh`)

## Architecture & Data Flow

### Single-File Architecture

The entire library lives in `libBIDS.sh`. There is no build step — source the file
or run it directly.

```
Directory tree → filename parsing → TSV table → filtering / linking / extraction / iteration
                     ↓                   ↓
          suffix+extension         POSIX AWK / Bash
              glob match         (string arg or stdin)
```

### Core Parsing Flow

1. **Pattern matching**: Bash extended-glob patterns select files by schema +
   derivative suffixes and extensions (permissive entity matching). Also matched:
   suffix-only sidecars (`T1w.json`), core/table files (`dataset_description.json`,
   `genetic_info.json`, `participants`/`samples`/`phenotype/*` `.tsv`/`.json` at
   dataset or `derivatives/<pipeline>/` root), directory recordings (`.ds`,
   `.mefd`, `.ome.zarr`, and BTI/4D `*_meg/` under `meg/`), and MEG
   `*_headshape.*`. `find -L` follows symlinked directories, skips non-recording
   directories (`! -type d -print0`) while keeping broken symlinks (e.g.
   unretrieved DataLad/git-annex objects), and prunes `.*` plus default opaque
   directories when defaults are active and `.bidsignore` has no user `!`
   negation.
2. **Filename parsing**: `libBIDSsh_parse_filename` (and zero-subshell core
   `_libBIDSsh_parse_filename_core`) extracts entities into an associative array.
   Extension is the longest schema/derivative extension at the end of the filename
   (fallback: all after the first `.`, or `NA` when extensionless). Derivative
   pipeline roots (`derivatives/<pipe>/`) get `datatype=NA`. Tokens with a core
   column key (`path`, `datatype`, `derivatives`, `suffix`, `extension`) are
   ignored.
3. **JSON sidecar matching**: `libBIDSsh_table_link_json` (alias for
   `libBIDSsh_extension_json_rows_to_column_json_path`) matches by exact
   directory + filename stem (`path` minus `.<extension>`) by default, or resolves
   most-specific inherited sidecars within the same dataset/derivative pipeline
   with `--inherit`. `libBIDSsh_json_resolve_sidecars` and
   `libBIDSsh_json_load_inherited` expose the full ordered sidecar chain and
   merged metadata.
4. **Output**: 43-column standard TSV (`derivatives`, `datatype`, 35 schema
   entities + 3 derivative entities `from`/`to`/`mode`, custom entities,
   `suffix`, `extension`, `path`).

### Pipeline (typical order)

Functions work both with variable assignment and with Unix pipes (`|`):

```bash
libBIDSsh_parse_bids_to_table path/to/dataset \
  | libBIDSsh_table_link_json --inherit \
  | libBIDSsh_table_drop_na_columns \
  | libBIDSsh_table_filter -e "suffix:bold" -e "extension:nii.gz"
```

1. **Parse**: `libBIDSsh_parse_bids_to_table` — BIDS directory → TSV
2. *(optional)* `libBIDSsh_table_apply_bidsignore` (`libBIDSsh_apply_bidsignore`)
3. *(optional)* `libBIDSsh_table_link_json` (`libBIDSsh_extension_json_rows_to_column_json_path`) `[--inherit]`
4. *(optional)* `libBIDSsh_table_drop_na_columns` (`libBIDSsh_drop_na_columns`)
5. **Filter / Inspect**: `libBIDSsh_table_filter`, `libBIDSsh_table_row_count`, `libBIDSsh_table_columns`
6. **Extract**: `libBIDSsh_table_column_to_array` — column → Bash indexed array
7. **Iterate**: `libBIDSsh_table_iterator` (use `--var <table_var>` to avoid per-row argument copying) + `libBIDSsh_table_iterator_reset`

## Column Naming Convention (CRITICAL)

BIDS nomenclature (per `schema.json`, `objects.entities`) distinguishes three things
per entity:

| concept              | schema source     | example   | used as            |
|----------------------|-------------------|-----------|--------------------|
| entity **key**       | `.name`           | `sub`     | filename token     |
| entity **name**      | object key        | `subject` | **table column**   |
| entity display name  | `.display_name`   | `Subject` | not used here      |

Table columns use the entity **name** (long form), not the entity **key** (short
filename token): `sub` → `subject`, `ses` → `session`, `acq` → `acquisition`,
`rec` → `reconstruction`, `dir` → `direction`, `task` → `task`, `run` → `run`,
plus derivative entities `from`, `to`, `mode`.

**Unified Column Resolution:** Across **all** table functions (`libBIDSsh_table_filter`,
`libBIDSsh_table_column_to_array`, `libBIDSsh_table_iterator`,
`libBIDSsh_table_link_json`, `libBIDSsh_table_apply_bidsignore`,
`libBIDSsh_table_columns`), header lookup is:
- Case-sensitive
- Header name checked before 1-based numeric index (`1..NF`, supported in
  `table_filter`, `table_column_to_array`, and `table_iterator` sort keys)
- First column wins on duplicate header names

Passing an entity key like `sub` does not match and returns an error (`1` in
`table_filter`/`table_column_to_array`, `2` in `table_iterator`).

### Core Table Structure

Each row is one file (or directory recording). Standard header has 43 columns:
- `derivatives` — innermost pipeline name under `derivatives/<pipeline>/`, else `NA`
- `datatype` — BIDS datatype directory (`anat`, `func`, ..., `phenotype`), else `NA`
  (`derivatives/<pipeline>/` roots always have `datatype=NA`)
- Both are computed relative to the dataset root, so parent dirs above the root
  have no effect.
- 35 BIDS schema entities + 3 derivative entities (`from`, `to`, `mode`) + any
  custom entities; values hold the full `<key>-<label>` token (`sub-01`, `run-1`).
- `suffix` — file suffix (`bold`, `T1w`, `xfm`, `timeseries`, `pial`, ...), or full
  stem for core/table files (`dataset_description`, `genetic_info`, `participants`,
  `samples`, `phenotype/<name>`).
- `extension` — file extension without leading dot (`nii.gz`, `json`, `func.gii`,
  `surf.gii`, `h5`, `csv`), or `NA` when extensionless (e.g. BTI/4D `*_meg/` dirs).
- `path` — file path.
- *(optional)* `json_path` — added by `libBIDSsh_table_link_json`.

Values are written without escapes. A path containing a literal tab or newline
breaks TSV structure.

### Public API (14 functions + 3 uniform aliases = 17 `libBIDSsh_*` entry points)

Every public function supports `-h` / `--help` and validates arguments/types
explicitly.

- `libBIDSsh_parse_bids_to_table` — core BIDS parser (`--bidsignore`,
  `--no-bidsignore`, `--default-ignores`, `--no-default-ignores`,
  `--custom-entities <dir>`, `-h`/`--help`, `--`)
- `libBIDSsh_parse_filename` — parse one BIDS path into a `declare -A` array
  (`_libBIDSsh_parse_filename` kept as backwards-compatible alias)
- `libBIDSsh_table_filter` — POSIX AWK filtering (`-c/--columns`, `-r/--row-filter`,
  `-e/--equals`, `-v/--invert`, `-d/--drop-na`, stdin/`-`, `-h`/`--help`, `--`)
- `libBIDSsh_drop_na_columns` / alias `libBIDSsh_table_drop_na_columns` — drop
  all-`NA` columns (stdin/`-`, `-h`/`--help`, `--`)
- `libBIDSsh_table_row_count` — print non-empty data row count (stdin/`-`)
- `libBIDSsh_table_columns` — list header columns or test `--has <col>` (stdin/`-`)
- `libBIDSsh_extension_json_rows_to_column_json_path` / alias
  `libBIDSsh_table_link_json` — fold JSON rows into `json_path` (exact stem or
  `--inherit`, stdin/`-`)
- `libBIDSsh_apply_bidsignore` / alias `libBIDSsh_table_apply_bidsignore` — drop
  `.bidsignore`-excluded rows (`--default-ignores`, `--no-default-ignores`,
  stdin/`-`)
- `libBIDSsh_table_column_to_array` — extract column into indexed array (stdin `-`
  or redirected `< <(...)`, strict `true`/`false`)
- `libBIDSsh_table_iterator` — iterate rows into `declare -A` (`--var <table_var>`,
  `-r`/`--reverse`, `--no-sort`, 1-based numeric or named sort columns; exit `0`
  row / `1` EOF / `2` error)
- `libBIDSsh_table_iterator_reset` — release `_LIBBIDSSH_ITER_*` state for an array
- `libBIDSsh_json_to_associative_array` — parse one JSON object file into
  `declare -A` (no temp files; rejects 0-byte & multi-doc JSONL)
- `libBIDSsh_json_resolve_sidecars` — resolve ordered inheritance sidecar paths
  into indexed array (no `jq` needed)
- `libBIDSsh_json_load_inherited` — resolve and merge inherited JSON sidecars
  root-to-leaf via `jq` into `declare -A`

### Internal Functions (15)

- `_libBIDSsh_validate_var_name` — validate identifier syntax and reject reserved local prefixes
- `_libBIDSsh_check_var_type` — verify `assoc` or `non_assoc` target without mutating caller variable (Bash 4.3 safe)
- `_libBIDSsh_read_stdin` — slurp stdin into a variable via nameref
- `_libBIDSsh_normalize_path` — normalize path spelling without subprocesses
- `_libBIDSsh_relative_path` — compute path relative to a dataset root
- `_libBIDSsh_parse_filename_core` — zero-subshell core filename parser
- `_libBIDSsh_parse_filename` — backwards-compatible alias delegating to `libBIDSsh_parse_filename`
- `_libBIDSsh_load_custom_entities` — load and validate custom entities (`--custom-entities` > `LIBBIDSSH_CUSTOM_DIR` > `<script_dir>/custom`)
- `_libBIDSsh_compile_bidsignore_line` — compile one gitignore pattern to anchored ERE
- `_libBIDSsh_compile_bidsignore` — compile default ignores + root `.bidsignore`
- `_libBIDSsh_path_is_ignored` — test relative path against compiled patterns (last-match-wins)
- `_libBIDSsh_usage` — print parser/CLI usage text
- `_libBIDSsh_iterator_clear` — remove cached `_LIBBIDSSH_ITER_*` entries for one array
- `_libBIDSsh_var_eq_iter` — exact byte-for-byte comparison of a `--var` table variable against cached iterator table under `LC_ALL=C`
- `_libBIDSsh_json_files_to_assoc_array` — shared `jq -n -j` per-file validated NUL-delimited parser/merger

## Key Directories

```
libBIDS.sh/
├── libBIDS.sh                    # Main library (~3260 lines)
├── test_libBIDS.sh               # Unit & regression test suite (self-contained runner)
├── README.md                     # User documentation + API reference
├── AGENTS.md                     # AI assistant guidance (CLAUDE.md symlink)
├── schema.json                   # BIDS schema (NOT tracked in git; download it)
├── generate_entity_patterns.sh   # Utility: regenerate schema + derivative blocks
├── custom/                       # Custom entity definitions
│   └── custom_entities.json.tpl  # Template for custom entities
└── bids-examples/                # Test datasets (git submodule, pinned commit)
    ├── run_tests.sh              # BIDS validation script (bids-validator)
    └── default-config.json       # Validator config
```

## Development Commands

### Basic Usage

```bash
# Source the library (safe in non-strict shells)
source libBIDS.sh

# Parse a BIDS dataset to TSV
libBIDSsh_parse_bids_to_table path/to/bids/dataset

# Direct CLI execution (enables set -euo pipefail inside CLI block only)
./libBIDS.sh path/to/bids/dataset
```

### Testing

```bash
# Get the bids-examples submodule (once per clone)
git submodule update --init

# Run the unit test suite (works from any CWD)
./test_libBIDS.sh

# Also test with Bash 4.3 (minimum supported version) if available
/path/to/bash-4.3 ./test_libBIDS.sh

# Lint with ShellCheck
shellcheck -S warning libBIDS.sh test_libBIDS.sh generate_entity_patterns.sh
shellcheck -S info libBIDS.sh test_libBIDS.sh generate_entity_patterns.sh

# Validate BIDS compliance (requires bids-validator)
cd bids-examples && ./run_tests.sh
```

### Development Utilities

```bash
# Regenerate schema-derived + BIDS-Derivatives blocks (requires jq).
# Optional path argument defaults to ./schema.json.
curl -L -o /var/tmp/schema.json https://bids-specification.readthedocs.io/en/latest/schema.json
./generate_entity_patterns.sh /var/tmp/schema.json
```

## Code Conventions & Common Patterns

### Bash Requirements & Sourcing Hygiene

- **Bash ≥ 4.3** (associative arrays, namerefs, `readarray`).
- **Sourcing safety**: NEVER execute `set -euo pipefail` at top level! Enable
  `set -euo pipefail` only inside the direct-execution CLI block
  (`if ! (return 0 2>/dev/null); then`). All library functions must handle errors
  explicitly and work identically under both `set +euo pipefail` and
  `set -euo pipefail`.
- **Version check**: `if (return 0 2>/dev/null); then return 1; else exit 1; fi`
  so old shells are not terminated when sourcing.
- **Shell options (`shopt`)**: save and restore any changed option (`extglob`,
  `nullglob`, `failglob`, `nocasematch`). Always disable `failglob` when
  globbing optional files (Bash gives `failglob` precedence over `nullglob`).
- **Empty arrays under `set -u`**: before Bash 4.4, `"${arr[@]}"` and
  `"${!arr[@]}"` fail on empty arrays. Use `${arr[@]+"${arr[@]}"}` or guard with
  `if ((${#arr[@]} > 0)); then`.
- **Global state**: prefix all module-level globals with `_LIBBIDSSH_*` and guard
  mutable state initialization (`_LIBBIDSSH_*_INITIALIZED`) so re-sourcing does
  not wipe active iterators.
- **Nameref hygiene**: every function taking a variable name by nameref must
  prefix all its locals uniquely, call `_libBIDSsh_validate_var_name` and
  `_libBIDSsh_check_var_type` BEFORE mutating the target, and quote
  `local -n _ref="$name"`.

### Naming Conventions

- **Public functions**: `libBIDSsh_*` (`libBIDSsh_table_*` for table operations)
- **Internal functions**: `_libBIDSsh_*`
- **Module globals**: `_LIBBIDSSH_*`
- **Nameref locals**: unique per-function prefix (`_libbidssh_pf_`, `_libbidssh_c2a_`,
  `_lbit_`, `_libbidssh_eq_`, `_libbidssh_j2a_`, `_libbidssh_jrs_`,
  `_libbidssh_jli_`, `_libbidssh_v_`, `_libbidssh_np_`, `_libbidssh_rp_`)

### Option Parsing Pattern (`libBIDSsh_table_filter`)

```bash
while (($# > 0)); do
  case "$1" in
    -h | --help) ...; return 0 ;;
    -c | --columns)
      (($# < 2)) && { echo "Error: $1 requires an argument" >&2; return 1; }
      [[ -z "$2" ]] && { echo "Error: $1 requires a non-empty column list" >&2; return 1; }
      columns+="${columns:+,}$2"; shift 2 ;;
    -r | --row-filter)
      (($# < 2)) && { echo "Error: $1 requires an argument" >&2; return 1; }
      [[ "$2" != *:* || "$2" == *$'\n'* ]] && { echo "Error: ..." >&2; return 1; }
      row_filters_str+="R"$'\t'"${2%%:*}"$'\t'"${2#*:}"$'\n'; shift 2 ;;
    -e | --equals)
      (($# < 2)) && { echo "Error: $1 requires an argument" >&2; return 1; }
      [[ "$2" != *:* || "$2" == *$'\n'* ]] && { echo "Error: ..." >&2; return 1; }
      row_filters_str+="E"$'\t'"${2%%:*}"$'\t'"${2#*:}"$'\n'; shift 2 ;;
    -d | --drop-na) ... ;;
    -v | --invert) invert_filter="1"; shift ;;
    --) shift; ... ;;
    -*) echo "Error: Unknown option: $1" >&2; return 1 ;;
    *) echo "Error: Unexpected argument: $1" >&2; return 1 ;;
  esac
done
```

### Row-Filter Syntax

- `-r` / `--row-filter col:regex`: split at first `:`, unanchored AWK extended
  regex (`~`). Use `^...$` for exact regex matches.
- `-e` / `--equals col:value`: split at first `:`, fixed-string exact equality
  (`==`); safe for dynamic shell variables containing regex metacharacters.
- Multiple `-r` and `-e` filters combine with AND; `-v`/`--invert` keeps the
  exact complement.

### Discovery (`find` + Glob Pattern Usage)

`libBIDSsh_parse_bids_to_table` compiles `.bidsignore` first so `find` prunes
`.*` and default opaque dirs (`/sourcedata/`, `/code/`, `/stimuli/`, `/log/`,
`/doc/`, `/logs/`, `/docs/`) only when defaults are enabled and `.bidsignore`
contains no user `!` negation. Directory recordings (`*.ds`, `*.mefd`,
`*.ome.zarr`, `*/meg/*_meg`) are emitted via `-print0 -prune`; remaining entries
use `! -type d -print0` (keeping broken symlinks while excluding non-recording
dirs). Output is sorted with `sort -z` / `gsort -z` or a portable Bash/sort
fallback, and matched against `pattern`, `stem_pattern`, `headshape_pattern`,
`table_pattern`, and `bti_meg_pattern` with `extglob` on and `nocasematch` off.

### AWK Integration

Write POSIX AWK only (no arrays of arrays, no `length(array)`, initialize flags
in `BEGIN`, guard `END` on failure). Always:
- Pass arbitrary strings and regexes via `ENVIRON` (never `awk -v`, which
  processes backslash escapes).
- Write errors to stderr via `print "..." | "cat 1>&2"; close("cat 1>&2")`
  (never `> "/dev/stderr"`, which truncates appended logs under `gawk --posix`).

### JSON Processing

`_libBIDSsh_json_files_to_assoc_array` uses `jq -n -j` (`reduce inputs`) with
per-file `input_filename` object counting and a NUL-delimited record stream
(`"K"`, key, typed value, trailing `"OK"` sentinel) via process substitution —
no temp files. Every file must contain exactly one JSON object (rejecting 0-byte
files, multi-document JSONL even when paired with empty files, and non-objects
before touching the target array); multiple files merge root-to-leaf with `+`.

### Entry Point Pattern

```bash
if ! (return 0 2>/dev/null); then
  set -euo pipefail
  if (($# == 0)); then
    echo "Error: missing BIDS dataset directory" >&2
    _libBIDSsh_usage >&2
    exit 1
  fi
  libBIDSsh_parse_bids_to_table "$@"
fi
```

## Important Files

- `libBIDS.sh`: Complete library (~3260 lines; verify function map with
  `grep -n '^libBIDSsh_\|^_libBIDSsh_' libBIDS.sh`).
- `test_libBIDS.sh`: Self-contained unit and regression test suite.
- `README.md`: User documentation and full API reference.
- `generate_entity_patterns.sh`: Single-pass `jq` generator reading
  `[path/to/schema.json]` (default `schema.json`), separating raw schema output
  from derivative additions and emitting entity arrays, `used_keys`, `used_names`,
  suffixes, extensions, `ext_regex`, `core_json_files`, `opaque_dirs`, and
  `datatype` regex.
- `custom/custom_entities.json.tpl`: Valid JSON template with `key` and `name`
  (legacy `pattern` field is optional and ignored).
- `bids-examples/`: Pinned upstream submodule (108 BIDS datasets + `docs/`,
  `tools/`).

## Runtime & Tooling Preferences

### Required Runtime
- **Bash ≥ 4.3**
- **POSIX AWK** (`gawk`, `mawk`, `original-awk`/`nawk`)
- **Core utilities**: `find` (`-L`, `-mindepth`, `-print0`), `sort` (GNU `-z` /
  `--version-sort`, BSD `-V` / `gsort`, or automatic fallback), `cat`,
  `readlink`, `dirname`

### Optional Dependencies
- **`jq`**: JSON object loading (`libBIDSsh_json_to_associative_array`,
  `libBIDSsh_json_load_inherited`), custom entity files, and
  `generate_entity_patterns.sh`
- **`bids-validator`**: BIDS compliance checks inside `bids-examples/`

### Tooling & CI Constraints
- `test_libBIDS.sh`: each test runs in a subshell with `set -e` and `assert_*`
  failure tracking; use `skip_test "<reason>"`, `${bids_examples}/<dataset>`,
  and fixtures under `${test_tmpdir}`. Avoid regex `sub(root, ...)` in AWK test
  helpers (use `index`/`substr` via `ENVIRON`) and avoid hardcoded numeric
  column positions.
- CI (`.github/workflows/tests.yml`):
  - `test`: matrix of Bash (`system`, `4.3` with verified SHA-256 built in
    `$RUNNER_TEMP`) × AWK (`gawk`, `mawk`, `original-awk`, `gawk-posix`),
    asserting `Skipped: 0`, and validating all 108 `bids-examples/` datasets
    (default, `--no-bidsignore`, and `link_json -> drop_na_columns` TSV
    consistency)
  - `test-no-jq`: purges `jq` and runs core unit tests + pipeline
  - `lint`: `shellcheck -S warning`, `jq` validation of
    `custom/custom_entities.json.tpl`, and `generate_entity_patterns.sh` smoke
    check
- Code follows the Google Shell Style Guide and must pass `shellcheck -S warning`
  (and aim for 0 notices under `shellcheck -S info`).

## Common Workflows

### Piped Filtering & Extraction

```bash
source libBIDS.sh

filtered=$(
  libBIDSsh_parse_bids_to_table path/to/dataset \
    | libBIDSsh_table_link_json --inherit \
    | libBIDSsh_table_drop_na_columns \
    | libBIDSsh_table_filter -e "suffix:bold" -e "extension:nii.gz"
)

declare -a subjects=()
libBIDSsh_table_column_to_array "$filtered" "subject" subjects true true
```

### Iterating Over Rows

Use `--var <table_var>` to avoid per-row argument copying while keeping exact
byte-for-byte change detection under `LC_ALL=C`. Exit codes: `0` row loaded,
`1` normal EOF, `2` error (bad column/flag/array/sort failure, or `--var`
same-name/assoc). Call `libBIDSsh_table_iterator_reset row` after an early
`break` to release cached `_LIBBIDSSH_ITER_*` state.

```bash
declare -A row=()
while libBIDSsh_table_iterator --var filtered row "subject" "run"; do
  echo "${row[path]}"
done
```

### Inherited JSON Metadata

```bash
declare -a sidecars=()
libBIDSsh_json_resolve_sidecars "${row[path]}" path/to/dataset sidecars

declare -A metadata=()
libBIDSsh_json_load_inherited "${row[path]}" path/to/dataset metadata
```

## Architecture Decisions & Tradeoffs

- **Single file** — simple to source/drop-in; tradeoff: larger single script.
- **POSIX AWK for TSV ops** — fast, portable, zero deps; tradeoff: denser awk code.
- **Bash 4.3+** — associative arrays and namerefs; excludes macOS stock Bash 3.2.
- **Permissive matching** — flexibility over strict validation (does not replace
  `bids-validator`).
- **Schema + separated derivatives** — raw BIDS schema stays clean in
  `generate_entity_patterns.sh`, with common BIDS-Derivatives entities/suffixes/
  extensions maintained in a dedicated section.

## Risks & Limitations

1. **Missing `jq` and lossy array encoding** — JSON object parsing and custom
   entity loading write an error to stderr and return `1` when `jq` is missing.
   The `array:a,b` format joins items with `,` without escaping (`null` items
   become empty); use `jq` directly if lossless array decoding is needed.
2. **Permissive pattern matching** — may match non-BIDS-compliant files.
3. **Inherited JSON merging** — `libBIDSsh_json_load_inherited` merges top-level
   keys root-to-leaf with `jq` `+` (matching the BIDS Inheritance Principle for
   top-level keys; nested objects replace rather than deep-merge).
4. **Malformed custom entities** — invalid JSON or non-array `.entities` returns
   `1`; invalid/colliding keys (`^[a-zA-Z0-9]+$`) or names (`^[a-zA-Z0-9_]+$`)
   are skipped with a warning to stderr.
5. **`.bidsignore`** — only the root-level `.bidsignore` is read (no nested
   `.bidsignore` inheritance). Built-in defaults ignore `/sourcedata/`, `/code/`,
   `/stimuli/`, `/log/`, `/doc/`, `/logs/`, `/docs/`, `.**`, and `!/.bidsignore`
   (root-anchored; `/derivatives/` is not ignored). Negation (`!`) tests each
   relative path independently (last match wins), including dot-paths when a user
   `!` rule disables `find`'s `.*` prune. Escaped trailing whitespace (`\ `,
   counting even/odd backslashes), POSIX bracket classes, and directory-only
   trailing `/` (including `.ds`/`.mefd`/`.ome.zarr`/`*_meg` dirs) are supported.
6. **Control characters in paths** — literal tabs or newlines in filenames break
   TSV column/row structure.

## Start Here (for AI assistants)

1. **Understand BIDS** — see the [BIDS specification](https://bids-specification.readthedocs.io/).
2. **Read README.md** — usage overview, stdin/pipeline style, and full API reference.
3. **Read libBIDS.sh** — inline docstrings and `--help` text document every function.
4. **Mind column names** — use entity names (`subject`), not entity keys (`sub`).
5. **Run checks** — `./test_libBIDS.sh` and `shellcheck -S warning` (and `-S info`).
