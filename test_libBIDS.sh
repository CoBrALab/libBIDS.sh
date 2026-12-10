#!/usr/bin/env bash

set -euo pipefail

# Avoid matching current dir during glob tests if it isn't expected
shopt -u nullglob

# Resolve paths from the directory of this script, not from the CWD.
test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bids_examples="${test_dir}/bids-examples"

# shellcheck disable=SC1091
source "${test_dir}/libBIDS.sh"

# All fixtures go below this directory; it is removed on exit.
test_tmpdir="$(mktemp -d)"
trap 'rm -rf "${test_tmpdir}"' EXIT

# The example datasets come from the bids-examples git submodule.
if [[ ! -d "${bids_examples}/ds001" ]]; then
  echo "Error: ${bids_examples} is missing. Run: git submodule update --init" >&2
  exit 1
fi

# Simple test runner
tests_run=0
tests_passed=0
tests_failed=0
tests_skipped=0

# Exit status a test uses to report a skip (see skip_test).
readonly SKIP_STATUS=77

run_test() {
  # Run one test function and record PASS, FAIL or SKIP.
  # The test runs in a subshell with errexit on and outside of any
  # conditional context ("if", "||", ...). Thus a failed command fails the
  # test. An assertion that fails also fails the test, even when its status
  # is not checked, because assert_* set _assertion_failed.
  local name="$1"
  local func="$2"
  local rc=0

  tests_run=$((tests_run + 1))
  echo "Running $name..."
  set +e
  (
    set -e
    _assertion_failed=0
    "$func"
    ((_assertion_failed == 0))
  )
  rc=$?
  set -e

  if ((rc == 0)); then
    echo "  [PASS]"
    tests_passed=$((tests_passed + 1))
  elif ((rc == SKIP_STATUS)); then
    echo "  [SKIP]"
    tests_skipped=$((tests_skipped + 1))
  else
    echo "  [FAIL]"
    tests_failed=$((tests_failed + 1))
  fi
}

skip_test() {
  # Stop the current test and report it as skipped.
  # Usage: skip_test "reason"
  echo "    Skip: $1"
  exit "${SKIP_STATUS}"
}

assert_equals() {
  local expected="$1"
  local actual="$2"
  local msg="${3:-}"

  if [[ "$expected" != "$actual" ]]; then
    echo "    Assertion failed: $msg"
    echo "      Expected: '$expected'"
    echo "      Actual:   '$actual'"
    _assertion_failed=1
    return 1
  fi
  return 0
}

assert_contains() {
  local substring="$1"
  local string="$2"
  local msg="${3:-}"

  if [[ "$string" != *"$substring"* ]]; then
    echo "    Assertion failed: $msg"
    echo "      Expected to contain: '$substring'"
    echo "      Actual string:       '${string:0:200}...'"
    _assertion_failed=1
    return 1
  fi
  return 0
}

test_parse_filename() {
  local file="sub-01_ses-test_task-fingerfootlips_run-1_bold.nii.gz"
  declare -A file_info
  _libBIDSsh_parse_filename "$file" file_info

  assert_equals "sub-01" "${file_info[sub]:-}" "subject should be sub-01" || return 1
  assert_equals "ses-test" "${file_info[ses]:-}" "session should be ses-test" || return 1
  assert_equals "task-fingerfootlips" "${file_info[task]:-}" "task should be task-fingerfootlips" || return 1
  assert_equals "run-1" "${file_info[run]:-}" "run should be run-1" || return 1
  assert_equals "bold" "${file_info[suffix]:-}" "suffix should be bold" || return 1
  assert_equals "nii.gz" "${file_info[extension]:-}" "extension should be nii.gz" || return 1
  return 0
}

test_parse_filename_datatype_derivatives() {
  # Datatype must come from the file's parent directory anchored to a whole
  # path component, not a substring anywhere in the path.
  declare -A a
  _libBIDSsh_parse_filename "/data/study_func_proj/sub-01/anat/sub-01_T1w.nii.gz" a
  assert_equals "anat" "${a[datatype]:-}" "datatype must be anat despite 'func' in path" || return 1

  declare -A b
  _libBIDSsh_parse_filename "/data/sub-01/emg/sub-01_task-rest_emg.edf" b
  assert_equals "emg" "${b[datatype]:-}" "emg datatype should be detected" || return 1

  # No datatype directory -> NA
  declare -A c
  _libBIDSsh_parse_filename "/data/sub-01/sub-01_scans.tsv" c
  assert_equals "NA" "${c[datatype]:-}" "missing datatype dir should be NA" || return 1

  # Derivatives pipeline is the component right after 'derivatives/'.
  declare -A d
  _libBIDSsh_parse_filename "/data/derivatives/fmriprep/sub-01/anat/sub-01_desc-preproc_T1w.nii.gz" d
  assert_equals "fmriprep" "${d[derivatives]:-}" "derivatives pipeline should be fmriprep" || return 1
  assert_equals "anat" "${d[datatype]:-}" "derivative datatype should be anat" || return 1

  # A directory merely containing the word 'derivatives' must not match.
  declare -A e
  _libBIDSsh_parse_filename "/data/myderivatives/sub-01/anat/sub-01_T1w.nii.gz" e
  assert_equals "NA" "${e[derivatives]:-}" "'myderivatives' must not be treated as derivatives" || return 1

  return 0
}

test_parse_filename_relative_root() {
  # With the dataset root as third argument, datatype and derivatives come
  # from the path relative to the root, not from the directories above it.
  declare -A a
  _libBIDSsh_parse_filename "/x/derivatives/study/sub-01/anat/sub-01_T1w.nii.gz" a \
    "/x/derivatives/study"
  assert_equals "NA" "${a[derivatives]:-}" "'derivatives/' above the root is not a pipeline" || return 1
  assert_equals "anat" "${a[datatype]:-}" "datatype below the root is anat" || return 1
  assert_equals "/x/derivatives/study/sub-01/anat/sub-01_T1w.nii.gz" "${a[path]:-}" \
    "path column keeps the full path" || return 1

  # Nested derivatives: the innermost pipeline is the label.
  declare -A b
  _libBIDSsh_parse_filename \
    "/x/ds/derivatives/a/derivatives/b/sub-01/anat/sub-01_desc-x_T1w.nii.gz" b "/x/ds"
  assert_equals "b" "${b[derivatives]:-}" "nested derivatives give the innermost pipeline" || return 1

  # A root-level file has no datatype, also when the root is named 'anat'.
  declare -A c
  _libBIDSsh_parse_filename "/x/anat/task-rest_bold.json" c "/x/anat"
  assert_equals "NA" "${c[datatype]:-}" "root-level file has datatype NA" || return 1

  # Equivalent spellings of the root give the same values.
  declare -A d
  _libBIDSsh_parse_filename "./ds//derivatives/fs/sub-01/anat/sub-01_T1w.nii.gz" d "ds/"
  assert_equals "fs" "${d[derivatives]:-}" "root 'ds/' matches path './ds//...'" || return 1
  declare -A e
  _libBIDSsh_parse_filename "derivatives/fs/anat/x_T1w.json" e "."
  assert_equals "fs" "${e[derivatives]:-}" "root '.' with a relative path" || return 1
}

test_parse_filename_reserved_keys_dots() {
  # A token with the key of a computed column must not change that column.
  declare -A a
  _libBIDSsh_parse_filename "/d/sub-01/anat/sub-01_path-x_T1w.nii.gz" a "/d"
  assert_equals "/d/sub-01/anat/sub-01_path-x_T1w.nii.gz" "${a[path]:-}" \
    "'path-x' token must not replace the path" || return 1
  declare -A b
  _libBIDSsh_parse_filename \
    "/d/sub-01/anat/sub-01_datatype-y_derivatives-z_suffix-s_extension-e_T1w.json" b "/d"
  assert_equals "anat" "${b[datatype]:-}" "'datatype-y' must not replace datatype" || return 1
  assert_equals "NA" "${b[derivatives]:-}" "'derivatives-z' must not replace derivatives" || return 1
  assert_equals "T1w" "${b[suffix]:-}" "'suffix-s' must not replace suffix" || return 1
  assert_equals "json" "${b[extension]:-}" "'extension-e' must not replace extension" || return 1
  assert_equals "sub suffix extension datatype derivatives path" "${b[_key_order]:-}" \
    "reserved tokens must not be in the key order" || return 1

  # A '.' in an entity value must not move the suffix and extension.
  declare -A c
  _libBIDSsh_parse_filename "/d/sub-01/anat/sub-01_acq-a.b_T1w.nii.gz" c "/d"
  assert_equals "acq-a.b" "${c[acq]:-}" "dotted acq value is kept" || return 1
  assert_equals "T1w" "${c[suffix]:-}" "suffix with a dotted entity value" || return 1
  assert_equals "nii.gz" "${c[extension]:-}" "extension with a dotted entity value" || return 1
  # The longest schema extension is used.
  declare -A d
  _libBIDSsh_parse_filename "/d/sub-01/anat/sub-01_desc-x.y_T1w.dlabel.nii" d "/d"
  assert_equals "dlabel.nii" "${d[extension]:-}" "longest schema extension" || return 1
  assert_equals "desc-x.y" "${d[desc]:-}" "dotted desc value is kept" || return 1
  # Without a schema extension, the extension is all after the first '.'.
  declare -A e
  _libBIDSsh_parse_filename "/d/sub-01/anat/sub-01_T1w.foo.bar" e "/d"
  assert_equals "foo.bar" "${e[extension]:-}" "fallback to the first '.'" || return 1
  assert_equals "T1w" "${e[suffix]:-}" "fallback suffix" || return 1

  # The table rows have the correct values too.
  local ds="${test_tmpdir}/reserved_dots"
  mkdir -p "${ds}/sub-01/anat"
  touch "${ds}/sub-01/anat/sub-01_path-x_T1w.nii.gz" \
    "${ds}/sub-01/anat/sub-01_desc-a.b_T1w.nii.gz"
  local table
  table=$(libBIDSsh_parse_bids_to_table "${ds}")
  local -a paths suffixes extensions
  libBIDSsh_table_column_to_array "${table}" "path" paths false false
  libBIDSsh_table_column_to_array "${table}" "suffix" suffixes true false
  libBIDSsh_table_column_to_array "${table}" "extension" extensions true false
  assert_contains "${ds}/sub-01/anat/sub-01_path-x_T1w.nii.gz" "${paths[*]}" \
    "table path column keeps the real path" || return 1
  assert_equals "T1w" "${suffixes[*]}" "table suffix column" || return 1
  assert_equals "nii.gz" "${extensions[*]}" "table extension column" || return 1
}

test_parse_bids_to_table() {
  local bids_dir="${bids_examples}/ds001"
  local table
  table=$(libBIDSsh_parse_bids_to_table "$bids_dir")

  assert_contains "sub-01" "$table" "table should contain sub-01" || return 1
  assert_contains "task-balloonanalogrisktask" "$table" "table should contain task-balloonanalogrisktask" || return 1

  # Check header
  local header
  header=$(head -n 1 <<<"$table")
  # Columns use entity names (subject), not entity keys (sub).
  local fields=$'\t'"${header}"$'\t'
  assert_equals "derivatives	datatype	subject" "$(cut -f 1-3 <<<"$header")" \
    "header should start with derivatives, datatype, subject" || return 1
  assert_contains $'\tsession\t' "$fields" "header should contain session" || return 1
  assert_contains $'\ttask\t' "$fields" "header should contain task" || return 1
  assert_equals "suffix	extension	path" \
    "$(awk -F '\t' -v OFS='\t' '{ print $(NF - 2), $(NF - 1), $NF }' <<<"$header")" \
    "header should end with suffix, extension, path" || return 1
  if [[ "$fields" == *$'\tsub\t'* || "$fields" == *$'\tses\t'* ]]; then
    echo "    Assertion failed: header must not use entity keys sub/ses"
    return 1
  fi

  # Verify size roughly (this is a known dataset)
  local row_count
  row_count=$(wc -l <<<"$table")
  if ((row_count < 10)); then
    echo "    Assertion failed: dataset parsed seems too small ($row_count rows)"
    return 1
  fi
  return 0
}
# shellcheck disable=SC2016  # $1 and $2 expand in the child shell.
_custom_header() {
  # Source a library copy in a new shell, parse a dataset and print the
  # header columns that match "acq" or "body", one per line.
  # Usage: _custom_header <libBIDS.sh> <dataset> [cd_dir]
  (
    if [[ -n "${3:-}" ]]; then
      cd "$3"
    fi
    "${BASH}" -c 'source "$1" && libBIDSsh_parse_bids_to_table "$2"' _ "$1" "$2" |
      head -n 1 | tr '\t' '\n' | grep -e acq -e body || true
  )
}

# shellcheck disable=SC2016  # $1 and $2 expand in the child shell.
test_load_custom_entities() {
  if ! command -v jq >/dev/null 2>&1; then
    skip_test "jq not found"
  fi
  local root
  root=$(mktemp -d "${test_tmpdir}/custom.XXXXXX")
  mkdir -p "${root}/lib/custom" "${root}/link" "${root}/ds/sub-01/anat"
  cp "${test_dir}/libBIDS.sh" "${root}/lib/libBIDS.sh"
  touch "${root}/ds/sub-01/anat/sub-01_acq-x_bp-chest_T1w.nii.gz"
  local lib="${root}/lib/libBIDS.sh"
  local cfg="${root}/lib/custom/a.json"
  local out err rc

  # A key that is the same as a standard key or an earlier custom key, and a
  # name that is the same as a standard column, are skipped with a warning.
  printf '%s' '{"entities":[{"key":"bp","name":"bodypart","pattern":"p"},
    {"key":"bp","name":"bodypart2","pattern":"x"},
    {"key":"acq","name":"acquisition","pattern":"y"},
    {"key":"zz","name":"acquisition"}]}' >"$cfg"
  out=$(_custom_header "$lib" "${root}/ds" 2>/dev/null)
  assert_equals $'acquisition\nbodypart' "$out" \
    "duplicate custom keys/names must not add columns" || return 1
  err=$("${BASH}" -c 'source "$1" && libBIDSsh_parse_bids_to_table "$2"' \
    _ "$lib" "${root}/ds" 2>&1 >/dev/null)
  assert_contains "Warning: skipping custom entity key 'bp'" "$err" \
    "duplicate custom key must warn" || return 1
  assert_contains "Warning: skipping custom entity key 'acq'" "$err" \
    "custom key equal to a standard key must warn" || return 1
  assert_contains "Warning: skipping custom entity name 'acquisition'" "$err" \
    "custom name equal to a standard column must warn" || return 1

  # A valid underscore name is kept, and 'pattern' is optional.
  printf '%s' '{"entities":[{"key":"bp","name":"body_part"}]}' >"$cfg"
  out=$(_custom_header "$lib" "${root}/ds")
  assert_equals $'acquisition\nbody_part' "$out" \
    "underscore in a custom name must be kept and pattern is optional" || return 1

  # Invalid names (e.g. ';') are skipped with a warning.
  printf '%s' '{"entities":[{"key":"bp","name":"body;part"}]}' >"$cfg"
  err=$("${BASH}" -c 'source "$1" && libBIDSsh_parse_bids_to_table "$2"' \
    _ "$lib" "${root}/ds" 2>&1 >/dev/null)
  assert_contains "Warning: skipping invalid custom entity name 'body;part'" "$err" \
    "invalid ';' in custom name must warn and be skipped" || return 1

  # Malformed JSON is an error that names the file.
  printf '%s' '{"entities":[{"key":"bp","name":"bodypart"},]}' >"$cfg"
  rc=0
  err=$("${BASH}" -c 'source "$1" && libBIDSsh_parse_bids_to_table "$2"' \
    _ "$lib" "${root}/ds" 2>&1 >/dev/null) || rc=$?
  assert_equals "1" "$rc" "malformed custom JSON must return 1" || return 1
  assert_contains "invalid custom entity file '${cfg}'" "$err" \
    "malformed custom JSON must name the file" || return 1

  # custom/ is found next to the real file when sourced through a symlink,
  # and when CDPATH is set.
  printf '%s' '{"entities":[{"key":"bp","name":"bodypart","pattern":"p"}]}' >"$cfg"
  ln -s "$lib" "${root}/link/libBIDS.sh"
  out=$(_custom_header "${root}/link/libBIDS.sh" "${root}/ds")
  assert_equals $'acquisition\nbodypart' "$out" \
    "custom/ must be found through a symlinked libBIDS.sh" || return 1
  out=$(CDPATH=. _custom_header lib/libBIDS.sh ds "$root")
  assert_equals $'acquisition\nbodypart' "$out" \
    "custom/ must be found when CDPATH is set" || return 1

  # The loader must not change the caller's variables.
  out=$(
    "${BASH}" -c 'key=K name=N pattern=P json_file=J
      source "$1" && libBIDSsh_parse_bids_to_table "$2" >/dev/null
      echo "${key} ${name} ${pattern} ${json_file}"' _ "$lib" "${root}/ds"
  )
  assert_equals "K N P J" "$out" \
    "loader with custom files must not change caller variables" || return 1
  return 0
}

test_parse_bids_to_table_without_jq() {
  # The core parser must work when jq is not installed and no
  # custom/*.json file exists.
  shopt -s nullglob
  local custom_files=("${test_dir}"/custom/*.json)
  shopt -u nullglob
  if ((${#custom_files[@]} > 0)); then
    skip_test "custom/*.json exists, thus the parser needs jq"
  fi

  # Make a PATH with all commands of the current PATH, but not jq.
  local nojq_bin
  nojq_bin=$(mktemp -d "${test_tmpdir}/nojq.XXXXXX")
  local dir
  local cmd
  local -a path_dirs
  IFS=: read -r -a path_dirs <<<"$PATH"
  for dir in ${path_dirs[@]+"${path_dirs[@]}"}; do
    [[ -d "$dir" ]] || continue
    for cmd in "$dir"/*; do
      [[ -x "$cmd" && ! -d "$cmd" ]] || continue
      [[ "${cmd##*/}" == "jq" ]] && continue
      [[ -e "${nojq_bin}/${cmd##*/}" ]] && continue
      ln -s "$cmd" "${nojq_bin}/${cmd##*/}"
    done
  done

  # Do not use "|| rc=$?" here: it would turn off errexit in the
  # command substitution and hide a failed command in the parser.
  local table
  local rc
  local err_file="${nojq_bin}.stderr"
  set +e
  table=$(
    set -e
    exec 2>"$err_file"
    # shellcheck disable=SC2016
    PATH="$nojq_bin" "${BASH}" -c '
      hash -r
      if command -v jq >/dev/null 2>&1; then
        echo "jq is still in PATH" >&2
        exit 2
      fi
      source "$1"
      libBIDSsh_parse_bids_to_table "$2"
    ' _ "${test_dir}/libBIDS.sh" "${bids_examples}/ds001"
  )
  rc=$?
  set -e

  assert_equals "0" "$rc" "parser should succeed without jq" || return 1
  assert_equals "" "$(<"$err_file")" "parser should write nothing to stderr" || return 1
  assert_equals "derivatives	datatype	subject" "$(head -n 1 <<<"$table" | cut -f 1-3)" \
    "header should start with derivatives, datatype, subject" || return 1
  assert_contains "sub-01" "$table" "table should contain sub-01" || return 1
  # Without jq, the parser must give the same table as with jq.
  local table_with_jq
  table_with_jq=$(libBIDSsh_parse_bids_to_table "${bids_examples}/ds001")
  assert_equals "$table_with_jq" "$table" \
    "ds001 table without jq should be the same as with jq" || return 1
  return 0
}

test_parse_bids_to_table_func_gii() {
  # GIFTI functional files (.func.gii) are in the BIDS schema extension list
  # (schema 2.0.0 / BIDS 1.11.2 and later). The parser must list them.
  local root="${test_tmpdir}/func_gii"
  mkdir -p "${root}/sub-01/func" "${root}/derivatives/prep/sub-01/func"
  touch "${root}/sub-01/func/sub-01_task-a_bold.nii.gz"
  touch "${root}/derivatives/prep/sub-01/func/sub-01_task-a_hemi-L_space-fsaverage_bold.func.gii"

  local table
  table=$(libBIDSsh_parse_bids_to_table "$root")

  assert_equals "3" "$(wc -l <<<"$table" | tr -d ' ')" \
    "table should have a header, the .nii.gz row and the .func.gii row" || return 1

  local gii_row
  gii_row=$(awk -F '\t' -v OFS='\t' '
    NR == 1 { for (i = 1; i <= NF; i++) col[$i] = i; next }
    $col["extension"] == "func.gii" {
      print $col["derivatives"], $col["hemisphere"], $col["space"], $col["suffix"]
    }' <<<"$table")
  assert_equals "prep	hemi-L	space-fsaverage	bold" "$gii_row" \
    ".func.gii row should have derivatives, hemisphere, space and suffix" || return 1

  # Real data: ds000001-fmriprep has .func.gii files. Its .bidsignore
  # excludes '*_bold.func.gii', thus parse it with --no-bidsignore.
  table=$(libBIDSsh_parse_bids_to_table --no-bidsignore "${bids_examples}/ds000001-fmriprep")
  gii_row=$(awk -F '\t' -v OFS='\t' '
    NR == 1 { for (i = 1; i <= NF; i++) col[$i] = i; next }
    $col["path"] ~ /sub-11_task-balloonanalogrisktask_run-1_space-fsaverage5_hemi-L_bold\.func\.gii$/ {
      print $col["subject"], $col["task"], $col["run"], $col["hemisphere"],
        $col["space"], $col["suffix"], $col["extension"]
    }' <<<"$table")
  assert_equals "sub-11	task-balloonanalogrisktask	run-1	hemi-L	space-fsaverage5	bold	func.gii" \
    "$gii_row" "ds000001-fmriprep .func.gii row should be in the table" || return 1
  return 0
}

# The test sets plain variables with the names of internal arrays.
# shellcheck disable=SC2034,SC2128,SC2178
test_parse_bids_to_table_no_leaks() {
  # The parser and _libBIDSsh_parse_filename must not change the variables or
  # the shell options of the caller.
  local root
  root=$(_make_bidsignore_fixture)
  local out
  out=$(
    entities_order=EO entities_name_order=ENO entity_key=EK entity_name=EN
    file=F key=K parts=P i=I
    shopt -s extglob globstar
    shopt -u nullglob
    libBIDSsh_parse_bids_to_table "$root" >/dev/null
    declare -A info
    _libBIDSsh_parse_filename "sub-01_task-rest_bold.nii.gz" info
    echo "${entities_order} ${entities_name_order} ${entity_key} ${entity_name}" \
      "${file} ${key} ${parts} ${i}"
    shopt -p extglob nullglob globstar || true
  )
  assert_equals "EO ENO EK EN F K P I
shopt -s extglob
shopt -u nullglob
shopt -s globstar" "$out" "caller variables and shell options must not change"
}

test_parse_bids_to_table_symlinked_dirs() {
  # Files below a symbolic link to a directory must be in the table. A link
  # loop must not make the parser loop forever.
  local base root
  base=$(mktemp -d "${test_tmpdir}/fixture.XXXXXX")
  root="${base}/ds"
  mkdir -p "${base}/store/sub-02/anat" "${base}/store/fmriprep/sub-01/anat" \
    "${root}/sub-01/anat" "${root}/derivatives"
  : >"${base}/store/sub-02/anat/sub-02_T1w.nii.gz"
  : >"${base}/store/fmriprep/sub-01/anat/sub-01_desc-preproc_T1w.nii.gz"
  : >"${root}/sub-01/anat/sub-01_T1w.nii.gz"
  ln -s "${base}/store/sub-02" "${root}/sub-02"
  ln -s "${base}/store/fmriprep" "${root}/derivatives/fmriprep"
  ln -s .. "${root}/sub-01/anat/loop"

  local paths
  paths=$(libBIDSsh_parse_bids_to_table "$root" 2>/dev/null |
    awk -F '\t' 'NR > 1 { print $NF }')
  assert_equals "${root}/derivatives/fmriprep/sub-01/anat/sub-01_desc-preproc_T1w.nii.gz
${root}/sub-01/anat/sub-01_T1w.nii.gz
${root}/sub-02/anat/sub-02_T1w.nii.gz" "$paths" \
    "rows below symlinked directories, once each, in path order"
}

test_parse_bids_to_table_directory_recordings() {
  # A directory-type recording (.ds, .mefd, .ome.zarr) is one row. The files
  # inside it are not rows. A directory-only .bidsignore pattern ('*.ds/')
  # drops the directory row, in the parser and in libBIDSsh_apply_bidsignore.
  local root
  root=$(mktemp -d "${test_tmpdir}/fixture.XXXXXX")
  mkdir -p "${root}/sub-01/meg/sub-01_task-a_meg.ds/sub" \
    "${root}/sub-01/micr/sub-01_sample-A_SPIM.ome.zarr/0"
  : >"${root}/sub-01/meg/sub-01_task-a_meg.ds/sub-01_task-a_meg.eeg"
  : >"${root}/sub-01/meg/sub-01_task-a_meg.ds/sub/sub-01_task-a_meg.json"
  : >"${root}/sub-01/micr/sub-01_sample-A_SPIM.ome.zarr/0/sub-01_SPIM.json"
  : >"${root}/sub-01/meg/sub-01_task-a_meg.json"

  local paths
  paths=$(libBIDSsh_parse_bids_to_table "$root" | awk -F '\t' 'NR > 1 { print $NF }')
  assert_equals "${root}/sub-01/meg/sub-01_task-a_meg.ds
${root}/sub-01/meg/sub-01_task-a_meg.json
${root}/sub-01/micr/sub-01_sample-A_SPIM.ome.zarr" "$paths" \
    "directory recordings are rows, their contents are not"

  printf '%s\n' '*.ds/' >"${root}/.bidsignore"
  paths=$(libBIDSsh_parse_bids_to_table "$root" | awk -F '\t' 'NR > 1 { print $NF }')
  assert_equals "${root}/sub-01/meg/sub-01_task-a_meg.json
${root}/sub-01/micr/sub-01_sample-A_SPIM.ome.zarr" "$paths" \
    "'*.ds/' in .bidsignore drops the .ds directory row"

  local raw
  raw=$(libBIDSsh_parse_bids_to_table --no-bidsignore "$root")
  paths=$(libBIDSsh_apply_bidsignore "$raw" "$root" | awk -F '\t' 'NR > 1 { print $NF }')
  assert_equals "${root}/sub-01/meg/sub-01_task-a_meg.json
${root}/sub-01/micr/sub-01_sample-A_SPIM.ome.zarr" "$paths" \
    "libBIDSsh_apply_bidsignore drops the .ds directory row for '*.ds/'"
}

test_parse_bids_to_table_core_files() {
  # Table files (participants, samples, phenotype/*) and suffix-only sidecars
  # (T1w.json) are rows. Their suffix is the whole stem. dataset_description.json
  # gets suffix 'dataset_description', not the atlas suffix 'description'.
  local root
  root=$(mktemp -d "${test_tmpdir}/fixture.XXXXXX")
  mkdir -p "${root}/sub-01/anat" "${root}/phenotype" "${root}/derivatives/fs"
  local f
  for f in participants.tsv participants.json samples.tsv samples.json \
    phenotype/acds_adult.tsv phenotype/acds_adult.json dataset_description.json \
    T1w.json acq-x_T1w.json README CHANGES genetic_info.json \
    sub-01/participants.tsv sub-01/anat/sub-01_T1w.nii.gz \
    derivatives/fs/participants.tsv derivatives/fs/dataset_description.json; do
    : >"${root}/${f}"
  done

  local rows
  rows=$(libBIDSsh_parse_bids_to_table "$root" |
    LIBBIDSSH_TEST_ROOT="${root}/" awk -F '\t' '
      BEGIN { root = ENVIRON["LIBBIDSSH_TEST_ROOT"] }
      NR == 1 { for (i = 1; i <= NF; i++) col[$i] = i; next }
      {
        p = $NF
        if (index(p, root) == 1) p = substr(p, length(root) + 1)
        print $col["derivatives"], $col["datatype"], $col["subject"],
          $col["acquisition"], $col["suffix"], $col["extension"], p
      }' | LC_ALL=C sort)
  assert_equals "NA NA NA NA T1w json T1w.json
NA NA NA NA dataset_description json dataset_description.json
NA NA NA NA genetic_info json genetic_info.json
NA NA NA NA participants json participants.json
NA NA NA NA participants tsv participants.tsv
NA NA NA NA samples json samples.json
NA NA NA NA samples tsv samples.tsv
NA NA NA acq-x T1w json acq-x_T1w.json
NA anat sub-01 NA T1w nii.gz sub-01/anat/sub-01_T1w.nii.gz
NA phenotype NA NA acds_adult json phenotype/acds_adult.json
NA phenotype NA NA acds_adult tsv phenotype/acds_adult.tsv
fs NA NA NA dataset_description json derivatives/fs/dataset_description.json
fs NA NA NA participants tsv derivatives/fs/participants.tsv" "$rows" \
    "core, table and suffix-only files with the stem as suffix"
}

test_parse_bids_to_table_discovery_bids_examples() {
  # The same file discovery on real bids-examples datasets.
  local paths
  paths=$(libBIDSsh_parse_bids_to_table "${bids_examples}/ds000246" |
    LIBBIDSSH_TEST_ROOT="${bids_examples}/ds000246/" awk -F '\t' '
      BEGIN { root = ENVIRON["LIBBIDSSH_TEST_ROOT"] }
      NR > 1 && $NF ~ /\.ds(\/|$)/ {
        p = $NF
        if (index(p, root) == 1) p = substr(p, length(root) + 1)
        print p
      }' | LC_ALL=C sort)
  assert_equals "sub-0001/meg/sub-0001_task-AEF_run-01_meg.ds
sub-0001/meg/sub-0001_task-AEF_run-02_meg.ds
sub-emptyroom/meg/sub-emptyroom_task-noise_run-01_meg.ds" "$paths" \
    "ds000246: the .ds directories are rows, the files inside them are not"

  local rows
  rows=$({
    libBIDSsh_parse_bids_to_table "${bids_examples}/ds001"
    libBIDSsh_parse_bids_to_table "${bids_examples}/ds000248"
  } | LIBBIDSSH_TEST_ROOT="${bids_examples}/" awk -F '\t' '
      BEGIN { ex = ENVIRON["LIBBIDSSH_TEST_ROOT"] }
      $NF ~ /\/(ds001\/participants\.tsv|ds000248\/T1w\.json)$/ {
        p = $NF
        if (index(p, ex) == 1) p = substr(p, length(ex) + 1)
        print $2, $(NF - 2), $(NF - 1), p
      }')
  assert_equals "NA participants tsv ds001/participants.tsv
NA T1w json ds000248/T1w.json" "$rows" \
    "ds001 participants.tsv and ds000248 root T1w.json are rows"

  rows=$(libBIDSsh_parse_bids_to_table "${bids_examples}/pheno004" |
    LIBBIDSSH_TEST_ROOT="${bids_examples}/pheno004/" awk -F '\t' '
      BEGIN { root = ENVIRON["LIBBIDSSH_TEST_ROOT"] }
      $2 == "phenotype" {
        p = $NF
        if (index(p, root) == 1) p = substr(p, length(root) + 1)
        print $(NF - 2), $(NF - 1), p
      }' | LC_ALL=C sort)
  assert_equals "ace json phenotype/ace.json
ace tsv phenotype/ace.tsv
demographics json phenotype/demographics.json
demographics tsv phenotype/demographics.tsv" "$rows" \
    "pheno004: phenotype files have datatype 'phenotype'"
}

test_parse_bids_to_table_relative_columns() {
  # A dataset stored below a 'derivatives/<name>/' directory, or in a
  # directory named like a datatype, gets the same derivatives and datatype
  # columns for an absolute and a relative bidspath.
  local base root
  base=$(mktemp -d "${test_tmpdir}/fixture.XXXXXX")
  root="${base}/derivatives/anat"
  local f
  for f in sub-01/anat/sub-01_T1w.nii.gz task-rest_bold.json \
    derivatives/fmriprep/sub-01/anat/sub-01_desc-preproc_T1w.nii.gz \
    derivatives/fmriprep/derivatives/nested/sub-01/anat/sub-01_desc-x_T1w.nii.gz; do
    mkdir -p "$(dirname "${root}/${f}")"
    : >"${root}/${f}"
  done

  # Columns: derivatives, datatype, file name (the path differs by spelling).
  local expected="NA NA task-rest_bold.json
NA anat sub-01_T1w.nii.gz
fmriprep anat sub-01_desc-preproc_T1w.nii.gz
nested anat sub-01_desc-x_T1w.nii.gz"
  local spelling rows
  for spelling in "${root}" "${root}/" "//${root}" "." "./" "../anat"; do
    rows=$(cd "${root}" && libBIDSsh_parse_bids_to_table "${spelling}" |
      awk -F '\t' 'NR > 1 { n = split($NF, p, "/"); print $1, $2, p[n] }' |
      LC_ALL=C sort)
    assert_equals "${expected}" "${rows}" "derivatives/datatype for bidspath '${spelling}'" || return 1
  done
}

test_parse_bids_to_table_relative_columns_bids_examples() {
  # A real dataset read through a 'derivatives/x/' link. Its own rows keep
  # derivatives NA, its real pipeline (brainvisa) keeps its name.
  local base link
  base=$(mktemp -d "${test_tmpdir}/fixture.XXXXXX")
  link="${base}/derivatives/x"
  mkdir -p "${base}/derivatives"
  ln -s "${bids_examples}/ieeg_epilepsy" "${link}"

  local via_link direct counts
  via_link=$(libBIDSsh_parse_bids_to_table "${link}" |
    LIBBIDSSH_TEST_ROOT="${link}/" awk -F '\t' -v OFS='\t' '
      BEGIN { root = ENVIRON["LIBBIDSSH_TEST_ROOT"] }
      { if (index($NF, root) == 1) $NF = substr($NF, length(root) + 1); print }')
  direct=$(libBIDSsh_parse_bids_to_table "${bids_examples}/ieeg_epilepsy" |
    LIBBIDSSH_TEST_ROOT="${bids_examples}/ieeg_epilepsy/" awk -F '\t' -v OFS='\t' '
      BEGIN { root = ENVIRON["LIBBIDSSH_TEST_ROOT"] }
      { if (index($NF, root) == 1) $NF = substr($NF, length(root) + 1); print }')
  counts=$(awk -F '\t' 'NR > 1 { n[$1]++ } END { for (k in n) print k, n[k] }' \
    <<<"${via_link}" | LC_ALL=C sort)
  assert_equals "NA 30
brainvisa 2" "${counts}" "ieeg_epilepsy below 'derivatives/x/': derivatives column"
  assert_equals "${direct}" "${via_link}" \
    "ieeg_epilepsy gives the same table through a 'derivatives/x/' link"
}

test_table_filter() {
  local table="col1	col2	col3
A	B	C
1	2	3
NA	B	C"

  local filtered
  filtered=$(libBIDSsh_table_filter "$table" -c "col1,col3")
  assert_equals "col1	col3
A	C
1	3
NA	C" "$filtered" "should keep only col1 and col3" || return 1

  local row_filtered
  row_filtered=$(libBIDSsh_table_filter "$table" -r "col2:B")
  assert_equals "col1	col2	col3
A	B	C
NA	B	C" "$row_filtered" "should keep only rows with col2=B" || return 1

  local invert_filtered
  invert_filtered=$(libBIDSsh_table_filter "$table" -r "col2:B" -v)
  assert_equals "col1	col2	col3
1	2	3" "$invert_filtered" "should keep only rows without col2=B" || return 1

  local drop_na_filtered
  drop_na_filtered=$(libBIDSsh_table_filter "$table" -d "col1")
  assert_equals "col1	col2	col3
A	B	C
1	2	3" "$drop_na_filtered" "should drop NA in col1" || return 1

  return 0
}

test_table_filter_patterns() {
  # Row filter patterns: split at the first ':' only, no backslash escape
  # processing, POSIX bracket classes, exact complement for --invert.
  local out

  local table="a	path
1	x:y
2	xnz
3	x.z"
  out=$(libBIDSsh_table_filter "$table" -r "path:x:z")
  assert_equals "a	path" "$out" "pattern with ':' must not be cut at the second ':'" || return 1

  out=$(libBIDSsh_table_filter "$table" -r 'path:^x\.z$' 2>&1)
  assert_equals "a	path
3	x.z" "$out" "'\\.' must match a literal dot, with no warning" || return 1

  out=$(libBIDSsh_table_filter "$table" -c a -r 'a:^[[:digit:]]+$')
  assert_equals "a
1
2
3" "$out" "POSIX bracket class in pattern" || return 1

  table="subject	suffix
sub-01	T1w
sub-01	bold
sub-02	bold"
  out=$(libBIDSsh_table_filter "$table" -r "suffix:bold" -r "subject:^sub-01$" -v)
  assert_equals "subject	suffix
sub-01	T1w
sub-02	bold" "$out" "--invert removes only rows that match all -r filters" || return 1

  return 0
}

test_table_filter_invert_complement() {
  # Rows kept by the -r filters plus rows kept with --invert = all rows.
  local full total matched inverted
  full=$(libBIDSsh_parse_bids_to_table "${bids_examples}/ds001")
  total=$(($(wc -l <<<"$full") - 1))
  matched=$(($(libBIDSsh_table_filter "$full" -r "task:balloon" -r "subject:^sub-01$" | wc -l) - 1))
  inverted=$(($(libBIDSsh_table_filter "$full" -r "task:balloon" -r "subject:^sub-01$" -v | wc -l) - 1))
  assert_equals "$total" "$((matched + inverted))" "normal + inverted rows = all rows (ds001)" || return 1

  return 0
}

test_table_filter_ds001() {
  # Column order, row filter and a backslash pattern on real data (ds001).
  local full out err
  full=$(libBIDSsh_parse_bids_to_table "${bids_examples}/ds001")

  out=$(libBIDSsh_table_filter "$full" -c "path,subject,run" -r "suffix:^bold$")
  assert_equals "path	subject	run" "$(head -n 1 <<<"$out")" "-c keeps the requested order (ds001)" || return 1
  assert_equals "49" "$(($(wc -l <<<"$out") - 1))" "-r 'suffix:^bold$' row count (ds001)" || return 1

  out=$(libBIDSsh_table_filter "$full" -r 'extension:^nii\.gz$' 2>"${test_tmpdir}/err")
  err=$(<"${test_tmpdir}/err")
  assert_equals "80" "$(($(wc -l <<<"$out") - 1))" "-r 'extension:^nii\\.gz$' row count (ds001)" || return 1
  assert_equals "" "$err" "'\\.' in a pattern must not give a warning (ds001)" || return 1

  return 0
}

test_table_filter_columns() {
  # Column selection: requested order, first of duplicate names, errors for
  # unknown names, index 0, index > NF and a missing option argument.
  local out err rc

  local table="c1	c2	c3	c4	c5	c6	c7	c8	c9	c10	c11	c12
1	2	3	4	5	6	7	8	9	10	11	12"
  out=$(libBIDSsh_table_filter "$table" -c "c12,c3,c10,c1")
  assert_equals "c12	c3	c10	c1
12	3	10	1" "$out" "-c keeps the requested order" || return 1

  out=$(libBIDSsh_table_filter "subject	json_path	json_path
sub-01	/a.json	NA" -c json_path)
  assert_equals "json_path
/a.json" "$out" "duplicate header name selects the first column" || return 1

  table="subject	task
sub-01	task-rest"
  local spec
  for spec in "-c sub" "-c 0" "-c 3" "-c subject,,task" "-r sub:x" "-d sub"; do
    rc=0
    # shellcheck disable=SC2086
    out=$(libBIDSsh_table_filter "$table" $spec 2>"${test_tmpdir}/err") || rc=$?
    err=$(<"${test_tmpdir}/err")
    assert_equals "1" "$rc" "'${spec}' must return 1" || return 1
    assert_equals "" "$out" "'${spec}' must print nothing to stdout" || return 1
    assert_contains "not found in header" "$err" "'${spec}' error message" || return 1
  done

  rc=0
  out=$(libBIDSsh_table_filter "subject	task" -r "sub:x" 2>/dev/null) || rc=$?
  assert_equals "1" "$rc" "unknown -r column on a header-only table must return 1" || return 1

  local opt
  for opt in -c -r -d; do
    rc=0
    err=$( (libBIDSsh_table_filter "$table" "$opt") 2>&1) || rc=$?
    assert_equals "1" "$rc" "'${opt}' without an argument must return 1" || return 1
    assert_contains "requires an argument" "$err" "'${opt}' without an argument" || return 1
  done

  rc=0
  err=$(libBIDSsh_table_filter "$table" -r "subject" 2>&1) || rc=$?
  assert_equals "1" "$rc" "-r without ':' must return 1" || return 1

  return 0
}

test_table_filter_posix_awk() {
  # The awk program must use POSIX awk only (mawk, BSD awk, gawk --posix).
  if ! command -v gawk >/dev/null 2>&1; then
    skip_test "gawk not found"
  fi
  local awkdir="${test_tmpdir}/posix_awk"
  mkdir -p "${awkdir}"
  printf '#!/bin/sh\nexec gawk --posix "$@"\n' >"${awkdir}/awk"
  chmod +x "${awkdir}/awk"

  local table="subject	task	run
sub-01	task-rest	run-1
sub-02	task-rest	NA"
  local out rc=0
  out=$(PATH="${awkdir}:${PATH}" libBIDSsh_table_filter "$table" \
    -c "run,subject" -r "task:rest" -r "subject:^sub-0[12]$" -d run 2>&1) || rc=$?
  assert_equals "0" "$rc" "table_filter must run on gawk --posix" || return 1
  assert_equals "run	subject
run-1	sub-01" "$out" "table_filter output on gawk --posix" || return 1

  return 0
}

test_empty_arrays_nounset() {
  # Bash < 4.4 treats "${arr[@]}" on an empty array as unbound under set -u.
  # Run the common calls with empty internal arrays (no -r filters, no custom
  # entities, no sort columns, empty result) and require no stderr output.
  # This test only catches regressions when the suite runs on bash 4.3.
  local table="col1	col2
A	B
1	2"
  local out err

  err=$( (set -u; libBIDSsh_table_filter "$table" -c "col1" >/dev/null) 2>&1)
  assert_equals "" "$err" "table_filter without -r must not error" || return 1
  out=$(set -u; libBIDSsh_table_filter "$table" -c "col1")
  assert_equals "col1
A
1" "$out" "table_filter without -r should keep col1" || return 1

  err=$( (set -u; libBIDSsh_parse_bids_to_table "${bids_examples}/ds001" >/dev/null) 2>&1)
  assert_equals "" "$err" "parser without custom entities must not error" || return 1

  out=$(
    set -u
    declare -a values
    libBIDSsh_table_column_to_array "col1	col2" "col1" values true true
    echo "n=${#values[@]}"
  ) 2>&1
  assert_equals "n=0" "$out" "column_to_array on a header-only table" || return 1

  out=$(
    set -u
    declare -A row
    local n=0
    while libBIDSsh_table_iterator "$table" row; do n=$((n + 1)); done
    echo "n=${n}"
  ) 2>&1
  assert_equals "n=2" "$out" "iterator without sort columns or -r" || return 1

  return 0
}

test_drop_na_columns() {
  local table="col1	col2	col3
A	NA	C
1	NA	3"

  local cleaned
  cleaned=$(libBIDSsh_drop_na_columns "$table")
  assert_equals "col1	col3
A	C
1	3" "$cleaned" "should drop col2 because it's only NA" || return 1

  return 0
}

test_drop_na_columns_short_last_row() {
  # The column count comes from the header, not from the last row.
  local table="a	b	c
1	NA	3
4	NA"

  local cleaned
  cleaned=$(libBIDSsh_drop_na_columns "$table")
  assert_equals "a	c
1	3
4	" "$cleaned" "short last row should not drop column c" || return 1

  return 0
}

test_drop_na_columns_trailing_newline() {
  # A trailing newline must not remove all columns.
  local table
  table=$'a\tb\tc\nNA\t1\tNA\n2\tNA\tNA\n'

  local cleaned
  cleaned=$(libBIDSsh_drop_na_columns "$table")
  assert_equals "a	b
NA	1
2	NA" "$cleaned" "trailing newline should keep data columns" || return 1

  return 0
}

test_drop_na_columns_header_only() {
  # A table without data rows keeps its header.
  local cleaned
  cleaned=$(libBIDSsh_drop_na_columns "subject	task	path")
  assert_equals "subject	task	path" "$cleaned" \
    "header-only table should keep its header" || return 1

  return 0
}

test_drop_na_columns_bids_examples() {
  # On real data, keep exactly the columns that have a value that is not NA.
  local table
  table=$(libBIDSsh_parse_bids_to_table "${bids_examples}/ds001")

  # Find the expected header column by column, without drop_na_columns.
  local -a header_fields
  IFS=$'\t' read -r -a header_fields <<<"${table%%$'\n'*}"
  local expected="" i
  for ((i = 1; i <= ${#header_fields[@]}; i++)); do
    # grep -c reads all input; grep -q can exit early, and then cut gets
    # SIGPIPE and pipefail makes the test fail at random.
    if (($(tail -n +2 <<<"$table" | cut -f "$i" | grep -cvx 'NA' || true) > 0)); then
      expected+="${expected:+$'\t'}${header_fields[i - 1]}"
    fi
  done

  local cleaned
  cleaned=$(libBIDSsh_drop_na_columns "$table")
  assert_equals "$expected" "$(head -n 1 <<<"$cleaned")" \
    "ds001 should keep only the columns that have data" || return 1

  cleaned=$(libBIDSsh_drop_na_columns "${table}"$'\n')
  assert_equals "$expected" "$(head -n 1 <<<"$cleaned")" \
    "ds001 with a trailing newline should keep the columns that have data" || return 1
  assert_equals "$(wc -l <<<"$table")" "$(wc -l <<<"$cleaned")" \
    "ds001 with a trailing newline should keep all rows" || return 1

  return 0
}

test_extension_json_rows_to_column_json_path() {
  local table="extension	path	subject
nii.gz	/path/to/data.nii.gz	sub-1
json	/path/to/data.json	sub-1
nii.gz	/path/to/other.nii.gz	sub-2"

  local updated
  updated=$(libBIDSsh_extension_json_rows_to_column_json_path "$table")

  # The json row is removed, its path goes to the matching row, and a row
  # without a sidecar gets NA.
  assert_equals "extension	path	subject	json_path
nii.gz	/path/to/data.nii.gz	sub-1	/path/to/data.json
nii.gz	/path/to/other.nii.gz	sub-2	NA" "$updated" "should fold json rows into json_path" || return 1

  return 0
}

test_extension_json_rows_to_column_json_path_trailing_newline() {
  local table
  table="$(printf 'subject\tsuffix\textension\tpath\nsub-01\tbold\tnii.gz\t/a_bold.nii.gz\n\n')"
  # Command substitution strips trailing newlines; add them back.
  table+=$'\n\n'

  local updated
  updated=$(libBIDSsh_extension_json_rows_to_column_json_path "$table")

  # Empty lines must not become "<empty>\tNA" rows.
  assert_equals "subject	suffix	extension	path	json_path
sub-01	bold	nii.gz	/a_bold.nii.gz	NA" "$updated" "should ignore empty lines" || return 1

  return 0
}

test_extension_json_rows_to_column_json_path_idempotent() {
  local table="subject	suffix	extension	path
sub-01	bold	nii.gz	/a_bold.nii.gz
sub-01	bold	json	/a_bold.json"

  local once twice
  once=$(libBIDSsh_extension_json_rows_to_column_json_path "$table")
  twice=$(libBIDSsh_extension_json_rows_to_column_json_path "$once")

  # A second call must not add a second json_path column.
  assert_equals "subject	suffix	extension	path	json_path
sub-01	bold	nii.gz	/a_bold.nii.gz	/a_bold.json" "$twice" "second call should return the table unchanged" || return 1

  return 0
}

test_extension_json_rows_to_column_json_path_bids_examples() {
  # asl001 has JSON sidecars with the same name as their data files.
  local table once
  table=$(libBIDSsh_parse_bids_to_table "${bids_examples}/asl001")
  once=$(libBIDSsh_extension_json_rows_to_column_json_path "$table")

  # A trailing newline must not add a row.
  assert_equals "$once" \
    "$(libBIDSsh_extension_json_rows_to_column_json_path "${table}"$'\n')" \
    "asl001 with a trailing newline should give the same rows" || return 1

  # A second call must not add a second json_path column.
  assert_equals "$once" \
    "$(libBIDSsh_extension_json_rows_to_column_json_path "$once")" \
    "asl001 second call should return the table unchanged" || return 1

  return 0
}

test_table_column_to_array() {
  local table="subject	session
sub-01	ses-1
sub-01	ses-2
sub-02	ses-1"

  declare -a subjects
  libBIDSsh_table_column_to_array "$table" "subject" subjects true true
  assert_equals "2" "${#subjects[@]}" "should have 2 unique subjects" || return 1
  assert_equals "sub-01" "${subjects[0]}" "first should be sub-01" || return 1
  assert_equals "sub-02" "${subjects[1]}" "second should be sub-02" || return 1

  return 0
}

# Each case runs in its own $(...) subshell on purpose.
# shellcheck disable=SC2030,SC2031
test_table_column_to_array_edge_cases() {
  local table="subject	session	path
sub-01	NA	/a
sub-01	NA	/b
sub-02	NA	/c"
  local out rc

  # A column that exists but has only NA values gives an empty array, not
  # an error.
  out=$(
    exec 2>&1
    declare -a values=(stale)
    rc=0
    libBIDSsh_table_column_to_array "$table" "session" values || rc=$?
    echo "rc=${rc} n=${#values[@]}"
  )
  assert_equals "rc=0 n=0" "$out" "all-NA column must give rc=0 and an empty array" || return 1

  # A column that is not in the header is an error, also with no data rows.
  rc=0
  out=$(
    exec 2>&1
    declare -a values
    libBIDSsh_table_column_to_array "subject	path" "bogus" values
  ) || rc=$?
  assert_equals "1" "$rc" "missing column on a header-only table must give rc=1" || return 1
  assert_contains "not found" "$out" "missing column must print an error" || return 1

  # Column indices outside 1..number of columns are errors.
  rc=0
  (declare -a values; libBIDSsh_table_column_to_array "$table" 0 values) 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "column index 0 must give rc=1" || return 1
  rc=0
  (declare -a values; libBIDSsh_table_column_to_array "$table" 4 values) 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "column index > NF must give rc=1" || return 1

  # A trailing newline and empty values must not crash the unique filter.
  out=$(
    exec 2>&1
    declare -a values
    libBIDSsh_table_column_to_array $'subject\tpath\nsub-01\t/a\n' "subject" values
    declare -p values
  )
  assert_equals "$(declare -a values=(sub-01); declare -p values)" "$out" \
    "trailing newline must not add an empty value" || return 1
  out=$(
    exec 2>&1
    declare -a values
    libBIDSsh_table_column_to_array $'subject\tpath\nsub-01\t/a\n\t/b\n\t/c' "subject" values
    declare -p values
  )
  assert_equals "$(declare -a values=(sub-01 ""); declare -p values)" "$out" \
    "empty values must be unique-filtered without error" || return 1

  # The function must not change the caller's variables, and must fill
  # caller arrays that have the same names as the old internal variables.
  out=$(
    # shellcheck disable=SC2016
    "${BASH}" -c '
      source "$1"
      item=keep
      line=keep
      declare -a values
      libBIDSsh_table_column_to_array "$2" "subject" values
      echo "item=${item} line=${line}"
    ' _ "${test_dir}/libBIDS.sh" "$table" 2>&1
  )
  assert_equals "item=keep line=keep" "$out" "caller item/line must not change" || return 1
  local name
  for name in line item seen unique_array table_data array_ref column; do
    out=$(
      exec 2>&1
      declare -a "${name}"
      libBIDSsh_table_column_to_array "$table" "subject" "${name}" true true
      local -n _out_ref="${name}"
      echo "${_out_ref[*]}"
    )
    assert_equals "sub-01 sub-02" "$out" "caller array named '${name}'" || return 1
  done

  return 0
}

test_table_column_to_array_bids_examples() {
  # On real data, an all-NA column gives an empty array and status 0.
  local table
  table=$(libBIDSsh_parse_bids_to_table "${bids_examples}/ds001")

  local -a subjects=()
  libBIDSsh_table_column_to_array "$table" "subject" subjects
  local expected
  expected=$(find "${bids_examples}/ds001" -mindepth 1 -maxdepth 1 -type d \
    -name 'sub-*' | wc -l)
  assert_equals "16" "${expected// /}" "ds001 should have 16 subject folders" || return 1
  assert_equals "${expected// /}" "${#subjects[@]}" \
    "ds001 should give one value for each subject" || return 1

  # ds001 has no sessions, so the session column has only NA values.
  local out
  out=$(
    exec 2>&1
    declare -a sessions=(stale)
    rc=0
    libBIDSsh_table_column_to_array "$table" "session" sessions || rc=$?
    echo "rc=${rc} n=${#sessions[@]}"
  )
  assert_equals "rc=0 n=0" "$out" \
    "ds001 session column should give rc=0 and an empty array" || return 1

  return 0
}

test_table_iterator() {
  # Input is not sorted, so the order shows that the sort column is used.
  local table="subject	session
sub-02	ses-2
sub-01	ses-1
sub-03	ses-3"

  declare -A row
  local count=0
  local subj_str=""
  local ses_str=""
  while libBIDSsh_table_iterator "$table" row "subject"; do
    count=$((count + 1))
    subj_str="${subj_str}${row[subject]} "
    ses_str="${ses_str}${row[session]} "
  done

  assert_equals "3" "$count" "should iterate 3 times" || return 1
  assert_equals "sub-01 sub-02 sub-03 " "$subj_str" "should sort by subject" || return 1
  assert_equals "ses-1 ses-2 ses-3 " "$ses_str" "session should stay with its row" || return 1

  subj_str=""
  while libBIDSsh_table_iterator "$table" row "subject" -r; do
    subj_str="${subj_str}${row[subject]} "
  done
  assert_equals "sub-03 sub-02 sub-01 " "$subj_str" "-r should reverse the sort" || return 1
  return 0
}

test_table_iterator_direct_call() {
  # A call outside a "while" or "if" must not stop the caller under set -e,
  # and the row array must hold only the column keys.
  local table="a	b
1	2
3	4"
  declare -A row
  libBIDSsh_table_iterator "$table" row
  assert_equals "1 2" "${row[a]} ${row[b]}" "first direct call gives the first row" || return 1
  local keys
  keys="$(printf '%s\n' "${!row[@]}" | sort | tr '\n' ' ')"
  assert_equals "a b " "$keys" "row keys must be the column names only" || return 1
  libBIDSsh_table_iterator "$table" row
  assert_equals "3 4" "${row[a]} ${row[b]}" "second direct call gives the second row" || return 1
  local rc=0
  libBIDSsh_table_iterator "$table" row || rc=$?
  assert_equals "1" "$rc" "call after the last row returns 1" || return 1
  assert_equals "0" "${#row[@]}" "row is empty after the last row" || return 1
  return 0
}

test_table_iterator_state() {
  # The cursor is not kept in the row array. A different table or different
  # sort arguments start a new iteration. The same table continues.
  local t1="a
1
2
3"
  local t2="a
x
y
z"
  declare -A row
  local out=""

  while libBIDSsh_table_iterator "$t1" row; do
    [[ "${row[a]}" == "2" ]] && break
  done
  while libBIDSsh_table_iterator "$t2" row; do out+="${row[a]} "; done
  assert_equals "x y z " "$out" "a new table after break starts at its first row" || return 1

  out=""
  while libBIDSsh_table_iterator "$t1" row; do
    [[ "${row[a]}" == "1" ]] && break
  done
  while libBIDSsh_table_iterator "$t1" row -r; do out+="${row[a]} "; done
  assert_equals "3 2 1 " "$out" "new sort arguments after break start again" || return 1

  out=""
  while libBIDSsh_table_iterator "$t1" row; do
    [[ "${row[a]}" == "1" ]] && break
  done
  while libBIDSsh_table_iterator "$t1" row; do out+="${row[a]} "; done
  assert_equals "2 3 " "$out" "same table after break continues" || return 1

  out=""
  while libBIDSsh_table_iterator "$t1" row; do
    [[ "${row[a]}" == "1" ]] && break
  done
  row=()
  while libBIDSsh_table_iterator "$t1" row; do out+="${row[a]} "; done
  assert_equals "1 2 3 " "$out" "row=() after break starts again" || return 1

  out=""
  while libBIDSsh_table_iterator "$t1" row; do
    [[ "${row[a]}" == "1" ]] && break
  done
  libBIDSsh_table_iterator "" row || true
  while libBIDSsh_table_iterator "$t1" row; do out+="${row[a]} "; done
  assert_equals "1 2 3 " "$out" "an empty table resets the cursor" || return 1

  # A new array that is declared but has no value starts again, also when
  # saved state for that array name stays after a break (set -u is on).
  # The helper runs in this shell (not in a subshell), so the state stays.
  local _iter_out=""
  _iter_first_row() {
    local -A row
    while libBIDSsh_table_iterator "$t1" row; do
      _iter_out+="${row[a]} "
      [[ "${row[a]}" == "1" ]] && break
    done
  }
  _iter_first_row
  _iter_out+="|"
  _iter_first_row
  unset -f _iter_first_row
  assert_equals "1 |1 " "$_iter_out" "local -A row after break starts again" || return 1

  out=""
  while libBIDSsh_table_iterator "$t1" row; do
    [[ "${row[a]}" == "1" ]] && break
  done
  unset row
  declare -A row
  while libBIDSsh_table_iterator "$t1" row; do out+="${row[a]} "; done
  assert_equals "1 2 3 " "$out" "unset row and declare -A row starts again" || return 1

  local t3="__current_line	b
7	p"
  declare -A r
  libBIDSsh_table_iterator "$t3" r
  assert_equals "7" "${r[__current_line]}" "a column named __current_line keeps its value" || return 1

  # Nested loops with different array names are independent.
  declare -A inner
  out=""
  while libBIDSsh_table_iterator "$t1" row; do
    while libBIDSsh_table_iterator "$t2" inner; do out+="${row[a]}${inner[a]} "; done
  done
  assert_equals "1x 1y 1z 2x 2y 2z 3x 3y 3z " "$out" "nested loops with two arrays" || return 1
  return 0
}

test_table_iterator_empty_fields() {
  # Empty fields must stay in their column (tab is not collapsed).
  local table="a	b	c
1		3
4	5	"
  declare -A row
  local out=""
  while libBIDSsh_table_iterator "$table" row; do
    out+="[${row[a]}|${row[b]}|${row[c]}]"
  done
  assert_equals "[1||3][4|5|]" "$out" "empty fields keep their column" || return 1
  return 0
}

# These names are arrays in other tests; here they are plain strings on purpose.
# shellcheck disable=SC2128,SC2178
test_table_iterator_no_globals() {
  # The iterator must not change caller variables or add globals other than
  # its own _LIBBIDSSH_ITER_* state.
  local table="a	b
2	x
1	y"
  local i=I lines=L headers=H values=V col=C arg=A sorted_data=S
  local before after
  before="$(compgen -v | sort)"
  declare -A row
  local n=0
  while libBIDSsh_table_iterator "$table" row a; do n=$((n + 1)); done
  after="$(compgen -v | sort)"
  assert_equals "2" "$n" "iterates 2 rows" || return 1
  assert_equals "I L H V C A S" "$i $lines $headers $values $col $arg $sorted_data" \
    "caller variables are not changed" || return 1
  local added
  added="$(comm -13 <(echo "$before") <(echo "$after") |
    grep -v -e '^_LIBBIDSSH_ITER_' -e '^before$' -e '^row$' -e '^n$' || true)"
  assert_equals "" "$added" "no new global variables" || return 1
  return 0
}

test_table_iterator_array_names() {
  # The row array can have the name of a local variable of the iterator
  # (for example "line" or "i"). The name reference must not resolve to a
  # local of the iterator.
  local table="a	b
2	x
1	y"
  local out=""
  declare -A line
  while libBIDSsh_table_iterator "$table" line; do
    out+="${line[a]}${line[b]} "
  done
  assert_equals "1y 2x " "$out" "row array named 'line'" || return 1
  out=""
  declare -A i
  while libBIDSsh_table_iterator "$table" i a -r; do
    out+="${i[a]}${i[b]} "
  done
  assert_equals "2x 1y " "$out" "row array named 'i'" || return 1
  local nm
  for nm in arg col idx resume table_data row_headers args_sig row_count \
    arr_name arr_ref values headers lines header sorted_data current_line \
    sort_keys reverse_sort name count; do
    out=""
    eval "declare -A ${nm}=()"
    while libBIDSsh_table_iterator "$table" "${nm}"; do
      eval "out+=\"\${${nm}[a]}\${${nm}[b]} \""
    done
    assert_equals "1y 2x " "$out" "row array named '${nm}'" || return 1
    unset "${nm}"
  done
  # Names with the reserved prefix give an error (exit 2)
  declare -A _lbit_row=()
  local rc=0
  libBIDSsh_table_iterator "$table" _lbit_row 2>/dev/null || rc=$?
  assert_equals "2" "$rc" "reserved prefix '_lbit_' is refused with exit 2" || return 1
  return 0
}

test_table_iterator_bids_examples() {
  # Iterate a real table (ds001). Each row gives the same order as "sort"
  # for the same keys, and the row array holds only the column names.
  local table table2
  table="$(libBIDSsh_parse_bids_to_table "${bids_examples}/ds001")"
  table2="$(libBIDSsh_parse_bids_to_table "${bids_examples}/ds002")"
  local ncols nrows sc rc pc
  ncols="$(head -n 1 <<<"$table" | awk -F'\t' '{print NF}')"
  nrows="$(tail -n +2 <<<"$table" | wc -l | tr -d ' ')"
  sc="$(head -n 1 <<<"$table" | tr '\t' '\n' | grep -n -x subject | cut -d: -f1)"
  rc="$(head -n 1 <<<"$table" | tr '\t' '\n' | grep -n -x run | cut -d: -f1)"
  pc="$(head -n 1 <<<"$table" | tr '\t' '\n' | grep -n -x path | cut -d: -f1)"
  local expected
  expected="$(tail -n +2 <<<"$table" |
    sort --version-sort -t$'\t' "-k${sc},${sc}" "-k${rc},${rc}" | cut -f "${pc}")"

  declare -A row
  local n=0 bad_keys=0 got=""
  while libBIDSsh_table_iterator "$table" row subject run; do
    n=$((n + 1))
    ((${#row[@]} == ncols)) || bad_keys=$((bad_keys + 1))
    got+="${row[path]}"$'\n'
  done
  assert_equals "${nrows}" "$n" "ds001: one iteration for each data row" || return 1
  assert_equals "0" "$bad_keys" "ds001: row keys are the column names only" || return 1
  assert_equals "$expected" "${got%$'\n'}" "ds001: order is the same as sort" || return 1

  # A direct call (not in "while" or "if") must not stop the test under set -e
  libBIDSsh_table_iterator "$table" row subject run
  assert_equals "$(head -n 1 <<<"$expected")" "${row[path]}" \
    "ds001: direct call gives the first sorted row" || return 1

  # The direct call leaves an open iteration on ds001, as a "break" does.
  # A loop over a different table (ds002) must start at its first row.
  local n2=0
  n2="$(tail -n +2 <<<"$table2" | wc -l | tr -d ' ')"
  n=0
  while libBIDSsh_table_iterator "$table2" row; do n=$((n + 1)); done
  assert_equals "${n2}" "$n" "ds002 after a break on ds001: all rows" || return 1
  return 0
}

test_json_to_associative_array() {
  command -v jq >/dev/null 2>&1 || skip_test "jq not found"
  local json_file
  json_file="$(mktemp -d "${test_tmpdir}/json.XXXXXX")/dataset_description.json"
  printf '%s\n' '{"Name": "Test dataset", "BIDSVersion": "1.0.2",' \
    '"RepetitionTime": 2.5, "Authors": ["A", "B"]}' >"$json_file"

  declare -A json_data
  libBIDSsh_json_to_associative_array "$json_file" json_data

  assert_equals "4" "${#json_data[@]}" "should have 4 keys" || return 1
  assert_equals "string:Test dataset" "${json_data[Name]:-}" "Name value" || return 1
  assert_equals "string:1.0.2" "${json_data[BIDSVersion]:-}" "BIDSVersion value" || return 1
  assert_equals "number:2.5" "${json_data[RepetitionTime]:-}" "RepetitionTime value" || return 1
  assert_equals "array:A,B" "${json_data[Authors]:-}" "Authors value" || return 1
  return 0
}

test_json_to_associative_array_roundtrip() {
  command -v jq >/dev/null 2>&1 || skip_test "jq not found"
  local dir
  dir="$(mktemp -d "${test_tmpdir}/json.XXXXXX")"
  printf '%s\n' '{"k=eq": "v", "Multi": "line1\nline2", "Eq": "a=",' \
    '"q\"": 1, "\"lead": 2, "Objs": [{"a": 1}], "Nested": [[1, 2]],' \
    '"Mixed": [1, null, true, "x"], "Obj": {"b": 1}, "After": 1}' \
    >"${dir}/round.json"

  declare -A json_data
  libBIDSsh_json_to_associative_array "${dir}/round.json" json_data

  assert_equals "10" "${#json_data[@]}" "should have 10 keys" || return 1
  assert_equals "string:v" "${json_data[k=eq]:-}" "key with '='" || return 1
  assert_equals $'string:line1\nline2' "${json_data[Multi]:-}" "multi-line value" || return 1
  assert_equals "string:a=" "${json_data[Eq]:-}" "value with trailing '='" || return 1
  assert_equals "number:1" "${json_data[q\"]:-}" "key with trailing quote" || return 1
  assert_equals "number:2" "${json_data[\"lead]:-}" "key with leading quote" || return 1
  assert_equals 'array:{"a":1}' "${json_data[Objs]:-}" "array of objects" || return 1
  assert_equals 'array:[1,2]' "${json_data[Nested]:-}" "array of arrays" || return 1
  assert_equals "array:1,,true,x" "${json_data[Mixed]:-}" "array of scalars" || return 1
  assert_equals 'object:{"b":1}' "${json_data[Obj]:-}" "object value" || return 1
  assert_equals "number:1" "${json_data[After]:-}" "key after an array of objects" || return 1

  # An empty key cannot be an array subscript; it is skipped, not fatal.
  printf '%s\n' '{"": 1, "a": 2}' >"${dir}/empty_key.json"
  libBIDSsh_json_to_associative_array "${dir}/empty_key.json" json_data 2>/dev/null
  assert_equals "1" "${#json_data[@]}" "empty key should be skipped" || return 1
  assert_equals "number:2" "${json_data[a]:-}" "key after empty key" || return 1

  # A "\u0000" in a string must not move the keys that come after it.
  printf '%s\n' '{"a": "x\u0000y", "b": 1, "c": 2}' >"${dir}/nul.json"
  libBIDSsh_json_to_associative_array "${dir}/nul.json" json_data
  assert_equals "3" "${#json_data[@]}" "NUL: should have 3 keys" || return 1
  assert_equals "string:xy" "${json_data[a]:-}" "NUL is removed from value" || return 1
  assert_equals "number:1" "${json_data[b]:-}" "key b after a NUL value" || return 1
  assert_equals "number:2" "${json_data[c]:-}" "key c after a NUL value" || return 1
  return 0
}

test_json_to_associative_array_errors() {
  command -v jq >/dev/null 2>&1 || skip_test "jq not found"
  local dir rc
  dir="$(mktemp -d "${test_tmpdir}/json.XXXXXX")"
  printf '%s\n' '{"TaskName": "rest"}' >"${dir}/first.json"
  printf '%s\n' '{"X": 1}' >"${dir}/second.json"
  printf '%s\n' '{"bad":' >"${dir}/bad.json"
  printf '%s\n' '[1, 2]' >"${dir}/top_array.json"

  # Keys from a previous file must not stay in the array.
  declare -A json_data
  libBIDSsh_json_to_associative_array "${dir}/first.json" json_data
  libBIDSsh_json_to_associative_array "${dir}/second.json" json_data
  assert_equals "1" "${#json_data[@]}" "array should be cleared" || return 1
  assert_equals "NA" "${json_data[TaskName]:-NA}" "no stale TaskName" || return 1

  rc=0
  libBIDSsh_json_to_associative_array "${dir}/bad.json" json_data 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "invalid JSON should return 1" || return 1
  assert_equals "0" "${#json_data[@]}" "array should be empty on error" || return 1

  rc=0
  libBIDSsh_json_to_associative_array "${dir}/top_array.json" json_data 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "top-level array should return 1" || return 1
  assert_equals "0" "${#json_data[@]}" "no keys from a top-level array" || return 1

  # The target must be an associative array; JSON keys are not arithmetic.
  # shellcheck disable=SC2034 # read by name in the function
  local -a indexed_data=()
  rc=0
  libBIDSsh_json_to_associative_array "${dir}/first.json" indexed_data 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "indexed array target should return 1" || return 1

  rc=0
  # shellcheck disable=SC2016
  PATH="${dir}/no_such_dir" "${BASH}" -c '
    hash -r
    source "$1"
    declare -A json_data=()
    libBIDSsh_json_to_associative_array "$2" json_data
  ' _ "${test_dir}/libBIDS.sh" "${dir}/first.json" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "missing jq should return 1" || return 1
  return 0
}

test_json_to_associative_array_bids_examples() {
  # Real sidecars from bids-examples. GeneratedBy in a derivatives
  # dataset_description.json is an array of objects; the keys after it
  # must not be lost. A second file must not keep keys from the first.
  command -v jq >/dev/null 2>&1 || skip_test "jq not found"
  local deriv_desc="${bids_examples}/synthetic/derivatives/fmriprep/dataset_description.json"
  local bold_json="${bids_examples}/ds001/task-balloonanalogrisktask_bold.json"
  local err
  declare -A json_data
  err="$(libBIDSsh_json_to_associative_array "$deriv_desc" json_data 2>&1 >/dev/null)"
  libBIDSsh_json_to_associative_array "$deriv_desc" json_data
  assert_equals "" "$err" "fmriprep dataset_description.json: no error" || return 1
  local generated_by="${json_data[GeneratedBy]:-NA}"
  local acknowledge="${json_data[HowToAcknowledge]:-NA}"
  assert_equals 'array:{"Name":"fMRIPrep",' "${generated_by:0:25}" \
    "GeneratedBy: array of objects as JSON text" || return 1
  assert_equals "string:Please cite our paper" "${acknowledge:0:28}" \
    "HowToAcknowledge after GeneratedBy is kept" || return 1

  libBIDSsh_json_to_associative_array "$bold_json" json_data
  assert_equals "RepetitionTime TaskName " \
    "$(printf '%s\n' "${!json_data[@]}" | sort | tr '\n' ' ')" \
    "ds001 bold sidecar: no stale keys from the first file" || return 1
  # jq 1.6 writes 2.0 as "2"; jq 1.7 and later keep "2.0".
  local repetition_time="${json_data[RepetitionTime]:-NA}"
  [[ "$repetition_time" =~ ^number:2(\.0)?$ ]] && repetition_time="number:2"
  assert_equals "number:2" "$repetition_time" "ds001 RepetitionTime" || return 1
  return 0
}

# Build a small self-contained BIDS-shaped fixture with a .bidsignore.
# Echoes the temp directory path (below test_tmpdir, removed on exit).
_make_bidsignore_fixture() {
  local root
  root=$(mktemp -d "${test_tmpdir}/fixture.XXXXXX")
  local files=(
    "sub-01/func/sub-01_task-rest_bold.nii.gz"
    "sub-02/func/sub-02_task-rest_bold.nii.gz"
    "sub-01/anat/sub-01_T1w.nii.gz"
    "sub-01/anat/sub-01_FLASH.nii.gz"
    "sourcedata/sub-01/anat/sub-01_T1w.nii.gz"
    "code/sub-01_T1w.nii.gz"
    "derivatives/junk/sub-01_desc-x_T1w.nii.gz"
  )
  local f
  for f in "${files[@]}"; do
    mkdir -p "${root}/$(dirname "$f")"
    : >"${root}/${f}"
  done
  printf '%s\n' '*_FLASH.nii.gz' '*_bold.nii.gz' '!sub-01_task-rest_bold.nii.gz' \
    >"${root}/.bidsignore"
  printf '%s' "$root"
}

# Count data rows (all non-empty lines after the header).
_row_count() { awk 'NR > 1 && $0 != "" { c++ } END { print c + 0 }' <<<"$1"; }

test_bidsignore_matcher() {
  local root
  root=$(mktemp -d "${test_tmpdir}/fixture.XXXXXX")
  printf '%s\n' '*_bold.nii.gz' '!sub-01_task-rest_bold.nii.gz' 'derivatives/junk/' \
    'a/b/anchored.nii.gz' '**/deep_FLASH.nii.gz' >"${root}/.bidsignore"
  _libBIDSsh_compile_bidsignore "$root" 1

  local rc=0
  _chk() { # path expected(0=ignored,1=kept) msg
    if _libBIDSsh_path_is_ignored "$1"; then local got=0; else local got=1; fi
    assert_equals "$2" "$got" "$3" || rc=1
  }
  _chk "sub-02/func/sub-02_task-rest_bold.nii.gz" 0 "basename glob ignores bold" # ignored
  _chk "sub-01/func/sub-01_task-rest_bold.nii.gz" 1 "negation re-includes bold"  # kept
  _chk "code/script.py" 0 "default ignore: code/"                                # ignored
  _chk "sourcedata/x/y_bold.nii.gz" 0 "default ignore: sourcedata/"              # ignored
  _chk "derivatives/junk/sub-01_T1w.nii.gz" 0 "directory pattern ignores subtree" # ignored
  _chk "derivatives/keep/sub-01_T1w.nii.gz" 1 "derivatives not ignored by default" # kept
  _chk "a/b/anchored.nii.gz" 0 "anchored path matches at root"                   # ignored
  _chk "x/a/b/anchored.nii.gz" 1 "anchored path does not match at depth"         # kept
  _chk "sub-01/anat/deep_FLASH.nii.gz" 0 "globstar matches across dirs"          # ignored
  _chk ".git/config" 0 "default ignore: .**"                                     # ignored

  rm -rf "$root"
  return $rc
}

test_bidsignore_defaults_match_validator() {
  # The defaults follow bids-validator: root-anchored sourcedata/ code/ stimuli/
  # log/ doc/, and '.**'. Directories with these names below the root are kept.
  local root
  root=$(mktemp -d "${test_tmpdir}/fixture.XXXXXX")
  _libBIDSsh_compile_bidsignore "$root" 1

  local rc=0
  _chk() { # path expected(0=ignored,1=kept) msg
    if _libBIDSsh_path_is_ignored "$1"; then local got=0; else local got=1; fi
    assert_equals "$2" "$got" "$3" || rc=1
  }
  _chk "doc/sub-01_T1w.nii.gz" 0 "default ignore: /doc/"
  _chk "log/sub-01_T1w.json" 0 "default ignore: /log/"
  _chk "stimuli/sub-01_T1w.nii.gz" 0 "default ignore: /stimuli/"
  _chk ".hidden/sub-01_T1w.nii.gz" 0 "default ignore: .** at root"
  _chk "sub-01/anat/.sub-01_T1w.nii.gz" 0 "default ignore: .** at depth"
  _chk "derivatives/p/code/sub-01_T1w.json" 1 "derivatives/p/code/ kept"
  _chk "derivatives/p/log/sub-01_T1w.json" 1 "derivatives/p/log/ kept"
  _chk "derivatives/p/sourcedata/sub-01/anat/sub-01_T1w.nii.gz" 1 \
    "derivatives/p/sourcedata/ kept"
  _chk "sub-01/code/sub-01_T1w.nii.gz" 1 "code/ below the root kept"
  _chk "docs/sub-01_T1w.nii.gz" 0 "default ignore: /docs/"
  _chk "logs/sub-01_T1w.json" 0 "default ignore: /logs/"

  rm -rf "$root"
  return $rc
}

test_bidsignore_parser() {
  local root
  root=$(_make_bidsignore_fixture)

  local default raw nodefault
  default=$(libBIDSsh_parse_bids_to_table "$root")
  raw=$(libBIDSsh_parse_bids_to_table --no-bidsignore "$root")
  nodefault=$(libBIDSsh_parse_bids_to_table --no-default-ignores "$root")

  local rc=0
  assert_equals "7" "$(_row_count "$raw")" "--no-bidsignore keeps all 7 files" || rc=1
  assert_equals "3" "$(_row_count "$default")" "default drops FLASH/bold/sourcedata/code" || rc=1
  assert_equals "5" "$(_row_count "$nodefault")" "--no-default-ignores keeps sourcedata+code" || rc=1

  # FLASH always dropped when honoring; sourcedata dropped only by defaults.
  [[ "$default" != *FLASH* ]] || { echo "    FLASH not dropped in default"; rc=1; }
  [[ "$nodefault" != *FLASH* ]] || { echo "    FLASH not dropped in --no-default-ignores"; rc=1; }
  [[ "$nodefault" == *sourcedata* ]] || { echo "    sourcedata missing in --no-default-ignores"; rc=1; }
  [[ "$default" != *sourcedata* ]] || { echo "    sourcedata not dropped by defaults"; rc=1; }
  # Negation keeps sub-01 rest bold but not sub-02.
  [[ "$default" == *"sub-01_task-rest_bold"* ]] || { echo "    negated bold missing"; rc=1; }
  [[ "$default" != *"sub-02_task-rest_bold"* ]] || { echo "    sub-02 bold not dropped"; rc=1; }

  rm -rf "$root"
  return $rc
}

test_bidsignore_parser_root_anchored_defaults() {
  local root
  root=$(mktemp -d "${test_tmpdir}/fixture.XXXXXX")
  local files=(
    "sub-01/anat/sub-01_T1w.nii.gz"
    "doc/sub-01_T1w.nii.gz"
    "code/sub-01_T1w.nii.gz"
    "derivatives/p/code/sub-01_T1w.json"
    "derivatives/p/log/sub-01_T1w.json"
    "derivatives/p/sourcedata/sub-01/anat/sub-01_T1w.nii.gz"
  )
  local f
  for f in "${files[@]}"; do
    mkdir -p "${root}/$(dirname "$f")"
    : >"${root}/${f}"
  done

  local table rc=0
  table=$(libBIDSsh_parse_bids_to_table "$root")
  assert_equals "4" "$(_row_count "$table")" "root doc/ and code/ dropped" || rc=1
  [[ "$table" != *"${root}/doc/"* ]] || { echo "    doc/ not dropped"; rc=1; }
  assert_contains "derivatives/p/code/sub-01_T1w.json" "$table" \
    "derivatives code/ kept" || rc=1
  assert_contains "derivatives/p/log/sub-01_T1w.json" "$table" \
    "derivatives log/ kept" || rc=1
  assert_contains "derivatives/p/sourcedata/sub-01/anat/sub-01_T1w.nii.gz" "$table" \
    "derivatives sourcedata/ kept" || rc=1

  rm -rf "$root"
  return $rc
}

test_bidsignore_parser_root_spelling() {
  # Equivalent spellings of bidspath keep the same rows. A failed strip of
  # the root must not let the default '.*' ignore drop every row.
  local root parent name
  root=$(_make_bidsignore_fixture)
  parent="${root%/*}"
  name="${root##*/}"

  local spelling count
  for spelling in "${root}" "${root}/" "${root}//" "//${root}" "${root}/." \
    "./${name}" "./${name}//" "${name}/"; do
    count=$(_row_count "$(cd "${parent}" && libBIDSsh_parse_bids_to_table "${spelling}")")
    assert_equals "3" "${count}" "rows for bidspath '${spelling}'" || return 1
  done
}

test_apply_bidsignore() {
  local root
  root=$(_make_bidsignore_fixture)

  local default raw applied
  default=$(libBIDSsh_parse_bids_to_table "$root")
  raw=$(libBIDSsh_parse_bids_to_table --no-bidsignore "$root")
  applied=$(libBIDSsh_apply_bidsignore "$raw" "$root")

  local rc=0
  assert_equals "$default" "$applied" "apply_bidsignore matches parser default" || rc=1

  rm -rf "$root"
  return $rc
}

test_apply_bidsignore_empty_fields() {
  # Empty TSV fields must not move the path column (IFS tab merging).
  local root
  root=$(mktemp -d "${test_tmpdir}/fixture.XXXXXX")
  local tab=$'\t'
  local header="derivatives${tab}desc${tab}path"
  local kept="NA${tab}${tab}${root}/sub-01/anat/sub-01_T1w.nii.gz"
  local dropped="NA${tab}${tab}${root}/doc/sub-01_T1w.nii.gz"
  local table
  table=$(printf '%s\n' "$header" "$kept" "$dropped")

  local applied rc=0
  applied=$(libBIDSsh_apply_bidsignore "$table" "$root") || rc=1
  assert_equals "$(printf '%s\n' "$header" "$kept")" "$applied" \
    "row with empty field kept, doc/ row dropped" || rc=1

  # Empty header field before the path column.
  local header2="derivatives${tab}${tab}path"
  applied=$(libBIDSsh_apply_bidsignore "$(printf '%s\n' "$header2" "$kept")" "$root") || rc=1
  assert_equals "$(printf '%s\n' "$header2" "$kept")" "$applied" \
    "empty header field does not shift path column" || rc=1

  rm -rf "$root"
  return $rc
}

test_main_entrypoint() {
  # Run libBIDS.sh as a script (with the bash that runs the tests).
  local script="${test_dir}/libBIDS.sh"
  local out err rc

  # No argument: error and usage on stderr, nothing on stdout, exit 1.
  rc=0
  out=$("$BASH" "$script" 2>"${test_tmpdir}/main.err") || rc=$?
  err=$(<"${test_tmpdir}/main.err")
  assert_equals "1" "$rc" "no argument exits 1" || return 1
  assert_equals "" "$out" "no argument writes nothing to stdout" || return 1
  assert_contains "Error: missing BIDS dataset directory" "$err" "no argument error on stderr" || return 1

  # --help and -h: usage on stdout, nothing on stderr, exit 0.
  local flag
  for flag in --help -h; do
    rc=0
    out=$("$BASH" "$script" "$flag" 2>"${test_tmpdir}/main.err") || rc=$?
    err=$(<"${test_tmpdir}/main.err")
    assert_equals "0" "$rc" "$flag exits 0" || return 1
    assert_contains "Usage: libBIDS.sh" "$out" "$flag usage on stdout" || return 1
    assert_contains "--no-bidsignore" "$out" "$flag lists --no-bidsignore" || return 1
    assert_contains "--bidsignore" "$out" "$flag lists --bidsignore" || return 1
    assert_contains "--default-ignores" "$out" "$flag lists --default-ignores" || return 1
    assert_contains "--custom-entities" "$out" "$flag lists --custom-entities" || return 1
    assert_equals "" "$err" "$flag writes nothing to stderr" || return 1
  done

  # --help after a valid option prints usage and exits 0.
  rc=0
  out=$("$BASH" "$script" --no-bidsignore --help 2>/dev/null) || rc=$?
  assert_equals "0" "$rc" "--no-bidsignore --help exits 0" || return 1
  assert_contains "Usage: libBIDS.sh" "$out" "--no-bidsignore --help usage on stdout" || return 1

  # --help after an unknown option must fail (exit 1) rather than exit 0.
  rc=0
  out=$("$BASH" "$script" --bogus --help 2>"${test_tmpdir}/main.err") || rc=$?
  err=$(<"${test_tmpdir}/main.err")
  assert_equals "1" "$rc" "--bogus --help must exit 1" || return 1
  assert_equals "" "$out" "--bogus --help prints nothing to stdout" || return 1
  assert_contains "Unknown option: --bogus" "$err" "--bogus --help reports unknown option" || return 1

  # -- stops option parsing so '--help' is treated as a directory path.
  rc=0
  out=$("$BASH" "$script" -- --help 2>"${test_tmpdir}/main.err") || rc=$?
  err=$(<"${test_tmpdir}/main.err")
  assert_equals "1" "$rc" "-- --help treats --help as missing directory" || return 1
  assert_contains "Directory '--help' does not exist" "$err" "-- --help directory error" || return 1

  # Direct execution on a real dataset matches libBIDSsh_parse_bids_to_table.
  local cli_out fn_out
  cli_out=$("$BASH" "$script" "${bids_examples}/ds001")
  fn_out=$(libBIDSsh_parse_bids_to_table "${bids_examples}/ds001")
  assert_equals "$fn_out" "$cli_out" "direct CLI execution matches library function" || return 1
}

test_apply_bidsignore_root_spelling() {
  # The table paths and the root can use different spellings of one
  # directory (relative or absolute, './x' or 'x').
  local root parent name
  root=$(_make_bidsignore_fixture)
  parent="${root%/*}"
  name="${root##*/}"

  local raw_rel raw_abs out
  raw_rel=$(cd "${parent}" && libBIDSsh_parse_bids_to_table --no-bidsignore "./${name}")
  raw_abs=$(libBIDSsh_parse_bids_to_table --no-bidsignore "${root}")

  out=$(cd "${parent}" && libBIDSsh_apply_bidsignore "${raw_rel}" "${root}" 2>&1)
  assert_equals "3" "$(_row_count "${out}")" "relative table, absolute root" || return 1
  out=$(cd "${parent}" && libBIDSsh_apply_bidsignore "${raw_rel}" "${name}/" 2>&1)
  assert_equals "3" "$(_row_count "${out}")" "'./x' table, 'x/' root" || return 1
  out=$(cd "${parent}" && libBIDSsh_apply_bidsignore "${raw_abs}" "./${name}" 2>&1)
  assert_equals "3" "$(_row_count "${out}")" "absolute table, relative root" || return 1
  mkdir -p "${parent}/work"
  out=$(cd "${parent}/work" && libBIDSsh_apply_bidsignore "${raw_abs}" "../${name}" 2>&1)
  assert_equals "3" "$(_row_count "${out}")" "absolute table, '../x' root" || return 1
  # A table path with a '..' component must not be tested as it is: the
  # default '.*' ignore would match it and drop every row.
  local raw_dotdot
  raw_dotdot=$(cd "${parent}" && libBIDSsh_parse_bids_to_table --no-bidsignore "${name}/../${name}")
  out=$(cd "${parent}" && libBIDSsh_apply_bidsignore "${raw_dotdot}" "${name}" 2>&1)
  assert_equals "3" "$(_row_count "${out}")" "'x/../x' table, 'x' root" || return 1
  local raw_up
  raw_up=$(cd "${root}/sub-02" && libBIDSsh_parse_bids_to_table --no-bidsignore ..)
  out=$(cd "${root}/sub-02" && libBIDSsh_apply_bidsignore "${raw_up}" . 2>"${root}.up.err")
  assert_equals "7" "$(_row_count "${out}")" "'..' table, '.' root keeps rows" || return 1
  assert_contains "Warning" "$(cat "${root}.up.err")" "'..' table, '.' root writes a warning" || return 1

  # Rows that are not below the root are kept, with a warning on stderr.
  local other err
  other=$(mktemp -d "${test_tmpdir}/other.XXXXXX")
  out=$(libBIDSsh_apply_bidsignore "${raw_abs}" "${other}" 2>"${other}.err")
  err=$(cat "${other}.err")
  assert_equals "7" "$(_row_count "${out}")" "rows not below the root are kept" || return 1
  assert_contains "Warning" "${err}" "a warning is written for rows not below the root" || return 1
}

# shellcheck disable=SC2016
test_sourcing_safety_and_shopt_hygiene() {
  local ds="${test_tmpdir}/hygiene_ds"
  mkdir -p "${ds}/sub-01/anat"
  : >"${ds}/sub-01/anat/sub-01_T1w.nii.gz"
  : >"${ds}/sub-01/anat/sub-01_t1w.nii.gz"
  printf '%s\n' '{"RepetitionTime": 2}' >"${ds}/sub-01/anat/sub-01_T1w.json"

  # Sourcing in a non-strict shell must not enable -e, -u, or pipefail, and must
  # preserve caller shopt settings and unprefixed CUSTOM_ENTITIES* variables.
  local out
  out=$("${BASH}" -c '
    set +euo pipefail
    opts_before="$-:$(set -o | awk "\$1==\"pipefail\"{print \$2}")"
    shopt -s nullglob failglob nocasematch
    shopt -u extglob
    shopts_before=$(shopt -p nullglob failglob nocasematch extglob || true)
    CUSTOM_ENTITIES="keep1"
    CUSTOM_ENTITY_KEYS="keep2"
    CUSTOM_ENTITY_NAMES="keep3"

    source "$1"

    opts_after="$-:$(set -o | awk "\$1==\"pipefail\"{print \$2}")"
    shopts_after_src=$(shopt -p nullglob failglob nocasematch extglob || true)

    tbl=$(libBIDSsh_parse_bids_to_table "$2")
    declare -A finfo=()
    libBIDSsh_parse_filename "${2}/sub-01/anat/sub-01_T1w.nii.gz" finfo "$2"
    declare -a col_vals=()
    libBIDSsh_table_column_to_array $'\''subject\nna\nNA\nsub-01'\'' "subject" col_vals
    applied=$(libBIDSsh_apply_bidsignore "$tbl" "$2")
    declare -a sidecars=()
    libBIDSsh_json_resolve_sidecars "${2}/sub-01/anat/sub-01_T1w.nii.gz" "$2" sidecars

    shopts_after_ops=$(shopt -p nullglob failglob nocasematch extglob || true)
    [[ "$opts_before" == "$opts_after" ]] && echo "OPTS_OK" || echo "OPTS_DIFF:$opts_before:$opts_after"
    [[ "$shopts_before" == "$shopts_after_src" ]] && echo "SHOPT_SRC_OK" || echo "SHOPT_SRC_DIFF"
    [[ "$shopts_before" == "$shopts_after_ops" ]] && echo "SHOPT_OPS_OK" || echo "SHOPT_OPS_DIFF"
    echo "CUSTOM=${CUSTOM_ENTITIES},${CUSTOM_ENTITY_KEYS},${CUSTOM_ENTITY_NAMES}"
    echo "COL_VALS=${col_vals[*]}"
    echo "ROWS=$(libBIDSsh_table_row_count "$tbl")"
    echo "APPLIED=$(libBIDSsh_table_row_count "$applied")"
    echo "SIDECARS=${#sidecars[@]}"
  ' _ "${test_dir}/libBIDS.sh" "$ds")
  assert_contains "OPTS_OK" "$out" "sourcing must not mutate set -euo pipefail" || return 1
  assert_contains "SHOPT_SRC_OK" "$out" "sourcing must not mutate shopt options" || return 1
  assert_contains "SHOPT_OPS_OK" "$out" "API calls must restore nullglob/failglob/nocasematch/extglob" || return 1
  assert_contains "CUSTOM=keep1,keep2,keep3" "$out" "unprefixed CUSTOM_ENTITIES* caller vars untouched" || return 1
  assert_contains "COL_VALS=na sub-01" "$out" "nocasematch must not drop lowercase 'na'" || return 1
  assert_contains "ROWS=2" "$out" "nocasematch must not match lowercase t1w (only T1w.nii.gz and T1w.json)" || return 1
  assert_contains "APPLIED=2" "$out" "apply_bidsignore works under caller failglob/nocasematch" || return 1
  assert_contains "SIDECARS=1" "$out" "json_resolve_sidecars works under caller failglob/nocasematch" || return 1

  # Re-sourcing libBIDS.sh must preserve an active table_iterator cursor.
  out=$("${BASH}" -c '
    source "$1"
    tbl=$'\''a\n1\n2\n3'\''
    declare -A row=()
    libBIDSsh_table_iterator "$tbl" row
    first="${row[a]}"
    source "$1"
    libBIDSsh_table_iterator "$tbl" row
    second="${row[a]}"
    echo "${first},${second}"
  ' _ "${test_dir}/libBIDS.sh")
  assert_equals "1,2" "$out" "re-sourcing preserves active iterator state" || return 1

  # Bash < 4.3 guard must return 1 (not exit) when sourced, and exit 1 when executed.
  local fake_lib="${test_tmpdir}/old_bash_guard.sh"
  sed '3s/< 4/< 99/' "${test_dir}/libBIDS.sh" >"$fake_lib"
  out=$("${BASH}" -c '
    rc=0
    source "$1" 2>/dev/null || rc=$?
    echo "ALIVE:${rc}"
  ' _ "$fake_lib")
  assert_equals "ALIVE:1" "$out" "version check returns 1 without killing sourcing shell" || return 1
  local rc=0
  "${BASH}" "$fake_lib" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "version check exits 1 when executed directly" || return 1
  return 0
}

# shellcheck disable=SC2016
test_caller_ifs_safety() {
  local ds="${test_tmpdir}/ifs_ds"
  mkdir -p "${ds}/sub-01/anat"
  : >"${ds}/sub-01/anat/sub-01_task-rest_T1w.nii.gz"

  local ifs_mode out
  for ifs_mode in nl tab empty; do
    out=$("${BASH}" -c '
      source "$1"
      case "$3" in
        nl) IFS=$'\''\n'\'' ;;
        tab) IFS=$'\''\t'\'' ;;
        empty) IFS="" ;;
      esac
      tbl=$(libBIDSsh_parse_bids_to_table "$2")
      hnf=$(head -n 1 <<<"$tbl" | awk -F"\t" "{print NF}")
      rnf=$(sed -n 2p <<<"$tbl" | awk -F"\t" "{print NF}")
      declare -A fi=()
      libBIDSsh_parse_filename "${2}/sub-01/anat/sub-01_task-rest_T1w.nii.gz" fi "$2"
      printf "%s:%s:%s:%s\n" "$hnf" "$rnf" "${fi[sub]}" "${fi[_key_order]}"
    ' _ "${test_dir}/libBIDS.sh" "$ds" "$ifs_mode")
    assert_equals "43:43:sub-01:sub task suffix extension datatype derivatives path" "$out" \
      "caller IFS=${ifs_mode} must not break column count or _key_order" || return 1
  done
  return 0
}

# shellcheck disable=SC2016
test_nameref_security_and_collisions() {
  local dir="${test_tmpdir}/nameref"
  mkdir -p "${dir}/sub-01/anat"
  : >"${dir}/sub-01/anat/sub-01_T1w.nii.gz"
  printf '%s\n' '{"RepetitionTime": 2, "TaskName": "rest"}' >"${dir}/sub-01/anat/sub-01_T1w.json"
  local jfile="${dir}/sub-01/anat/sub-01_T1w.json"
  local dfile="${dir}/sub-01/anat/sub-01_T1w.nii.gz"
  local marker="${dir}/pwned_marker"
  local inj="x[\$(touch '${marker}')]"
  local tbl=$'subject\tsuffix\nsub-01\tT1w'
  local rc

  # Command injection in variable names must never execute.
  rc=0; libBIDSsh_table_iterator "$tbl" "$inj" 2>/dev/null || rc=$?
  assert_equals "2" "$rc" "iterator rejects injection name with exit 2" || return 1
  rc=0; libBIDSsh_table_iterator_reset "$inj" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "iterator_reset rejects injection name" || return 1
  rc=0; libBIDSsh_table_column_to_array "$tbl" "subject" "$inj" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "column_to_array rejects injection name" || return 1
  rc=0; libBIDSsh_parse_filename "$dfile" "$inj" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "parse_filename rejects injection name" || return 1
  rc=0; libBIDSsh_json_resolve_sidecars "$dfile" "$dir" "$inj" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "json_resolve_sidecars rejects injection name" || return 1
  if command -v jq >/dev/null 2>&1; then
    rc=0; libBIDSsh_json_to_associative_array "$jfile" "$inj" 2>/dev/null || rc=$?
    assert_equals "1" "$rc" "json_to_associative_array rejects injection name" || return 1
    rc=0; libBIDSsh_json_load_inherited "$dfile" "$dir" "$inj" 2>/dev/null || rc=$?
    assert_equals "1" "$rc" "json_load_inherited rejects injection name" || return 1
  fi
  if [[ -e "$marker" ]]; then
    echo "    Assertion failed: command injection executed!"
    return 1
  fi

  # Invalid identifiers must return error even with set +e.
  local bad
  for bad in "foo-bar" "a b" "123" ""; do
    rc=0; (set +e; libBIDSsh_table_iterator "$tbl" "$bad" 2>/dev/null) || rc=$?
    assert_equals "2" "$rc" "iterator rejects invalid id '${bad}' with exit 2" || return 1
    rc=0; (set +e; libBIDSsh_table_column_to_array "$tbl" "subject" "$bad" 2>/dev/null) || rc=$?
    assert_equals "1" "$rc" "column_to_array rejects invalid id '${bad}'" || return 1
  done

  # Type mismatches must fail WITHOUT mutating caller variables.
  local my_scalar="untouched"
  local -a my_idx=(keep1 keep2)
  local -A my_assoc=([k]="v")
  rc=0; libBIDSsh_table_iterator "$tbl" my_scalar 2>/dev/null || rc=$?
  assert_equals "2" "$rc" "iterator rejects scalar with exit 2" || return 1
  assert_equals "untouched" "$my_scalar" "iterator must not mutate scalar" || return 1
  rc=0; libBIDSsh_table_iterator "$tbl" my_idx 2>/dev/null || rc=$?
  assert_equals "2" "$rc" "iterator rejects indexed array with exit 2" || return 1
  assert_equals "keep1 keep2" "${my_idx[*]}" "iterator must not mutate indexed array" || return 1
  rc=0; libBIDSsh_parse_filename "$dfile" my_scalar 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "parse_filename rejects scalar" || return 1
  assert_equals "untouched" "$my_scalar" "parse_filename must not mutate scalar" || return 1
  rc=0; libBIDSsh_table_column_to_array "$tbl" "subject" my_assoc 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "column_to_array rejects declare -A" || return 1
  assert_equals "v" "${my_assoc[k]}" "column_to_array must not mutate assoc array" || return 1
  rc=0; libBIDSsh_json_resolve_sidecars "$dfile" "$dir" my_assoc 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "json_resolve_sidecars rejects declare -A" || return 1
  assert_equals "v" "${my_assoc[k]}" "json_resolve_sidecars must not mutate assoc array" || return 1

  if command -v jq >/dev/null 2>&1; then
    rc=0; libBIDSsh_json_to_associative_array "$jfile" my_scalar 2>/dev/null || rc=$?
    assert_equals "1" "$rc" "json_to_associative_array rejects scalar" || return 1
    assert_equals "untouched" "$my_scalar" "json_to_associative_array must not mutate scalar" || return 1
    rc=0; libBIDSsh_json_to_associative_array "$jfile" my_idx 2>/dev/null || rc=$?
    assert_equals "1" "$rc" "json_to_associative_array rejects indexed array" || return 1
    assert_equals "keep1 keep2" "${my_idx[*]}" "json_to_associative_array must not mutate indexed array" || return 1
    rc=0; libBIDSsh_json_load_inherited "$dfile" "$dir" my_scalar 2>/dev/null || rc=$?
    assert_equals "1" "$rc" "json_load_inherited rejects scalar" || return 1
    assert_equals "untouched" "$my_scalar" "json_load_inherited must not mutate scalar" || return 1

    # Nameref collision names in json_to_associative_array.
    local nm out
    for nm in key value json_file array_name arr_ref tmp_file __libBIDSsh_json_kv; do
      out=$("${BASH}" -c '
        source "$1"
        eval "declare -A ${3}=()"
        libBIDSsh_json_to_associative_array "$2" "$3"
        eval "echo \${#${3}[@]}:\${${3}[TaskName]}"
      ' _ "${test_dir}/libBIDS.sh" "$jfile" "$nm")
      assert_equals "2:string:rest" "$out" "json_to_associative_array works with array named '${nm}'" || return 1
    done
    declare -A _libbidssh_j2a_bad=()
    rc=0; libBIDSsh_json_to_associative_array "$jfile" _libbidssh_j2a_bad 2>/dev/null || rc=$?
    assert_equals "1" "$rc" "json_to_associative_array rejects reserved _libbidssh_j2a_ prefix" || return 1
  fi

  # Nameref collision names in libBIDSsh_parse_filename (including 'i' which used to loop forever).
  local nm out
  for nm in i arr path root filename key_order clean_path rel_path dir parts part key value; do
    out=$("${BASH}" -c '
      source "$1"
      eval "declare -A ${3}=()"
      libBIDSsh_parse_filename "$2" "$3"
      eval "echo \${${3}[sub]}:\${${3}[suffix]}"
    ' _ "${test_dir}/libBIDS.sh" "$dfile" "$nm")
    assert_equals "sub-01:T1w" "$out" "parse_filename works with array named '${nm}'" || return 1
  done
  declare -A _libbidssh_pf_bad=()
  rc=0; libBIDSsh_parse_filename "$dfile" _libbidssh_pf_bad 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "parse_filename rejects reserved _libbidssh_pf_ prefix" || return 1

  # Nameref collision names in path helpers.
  for nm in p _np_out; do
    out=$("${BASH}" -c '
      source "$1"
      _libBIDSsh_normalize_path "./a//b/" "$2"
      eval "echo \"\${$2}\""
    ' _ "${test_dir}/libBIDS.sh" "$nm")
    assert_equals "a/b" "$out" "_libBIDSsh_normalize_path works with var named '${nm}'" || return 1
  done
  for nm in norm_path norm_root _rp_out; do
    out=$("${BASH}" -c '
      source "$1"
      _libBIDSsh_relative_path "ds/sub-01/x.nii" "ds" "$2"
      eval "echo \"\${$2}\""
    ' _ "${test_dir}/libBIDS.sh" "$nm")
    assert_equals "sub-01/x.nii" "$out" "_libBIDSsh_relative_path works with var named '${nm}'" || return 1
  done
  return 0
}

test_parse_filename_edge_cases() {
  local out rc
  out=$(libBIDSsh_parse_filename --help)
  assert_contains "Usage: libBIDSsh_parse_filename" "$out" "parse_filename --help prints usage" || return 1
  rc=0; libBIDSsh_parse_filename 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "parse_filename with 0 args returns 1" || return 1
  rc=0; libBIDSsh_parse_filename "a" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "parse_filename with 1 arg returns 1" || return 1
  declare -A info=()
  rc=0; libBIDSsh_parse_filename "a" info "r" "extra" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "parse_filename with 4 args returns 1" || return 1

  # Dotted entity with .func.gii must keep entities and longest schema extension.
  libBIDSsh_parse_filename "/d/sub-01/func/sub-01_acq-a.b_hemi-L_bold.func.gii" info "/d"
  assert_equals "acq-a.b" "${info[acq]:-}" "dotted acq with .func.gii" || return 1
  assert_equals "hemi-L" "${info[hemi]:-}" "hemi with .func.gii" || return 1
  assert_equals "bold" "${info[suffix]:-}" "suffix with .func.gii" || return 1
  assert_equals "func.gii" "${info[extension]:-}" "extension is func.gii" || return 1

  # Derivative surface/transform extensions (.surf.gii, .h5, .csv).
  libBIDSsh_parse_filename "/d/derivatives/prep/sub-01/anat/sub-01_hemi-L_pial.surf.gii" info "/d"
  assert_equals "surf.gii" "${info[extension]:-}" ".surf.gii extension" || return 1
  assert_equals "pial" "${info[suffix]:-}" ".surf.gii suffix" || return 1
  libBIDSsh_parse_filename "/d/derivatives/prep/sub-01/anat/sub-01_from-T1w_to-MNI_mode-image_xfm.h5" info "/d"
  assert_equals "from-T1w" "${info[from]:-}" "from entity" || return 1
  assert_equals "to-MNI" "${info[to]:-}" "to entity" || return 1
  assert_equals "mode-image" "${info[mode]:-}" "mode entity" || return 1
  assert_equals "h5" "${info[extension]:-}" ".h5 extension" || return 1

  # Derivative pipeline named like a datatype must NOT set datatype.
  libBIDSsh_parse_filename "/d/derivatives/anat/dataset_description.json" info "/d"
  assert_equals "anat" "${info[derivatives]:-}" "derivatives=anat" || return 1
  assert_equals "NA" "${info[datatype]:-}" "derivatives/anat/ root has datatype NA" || return 1
  libBIDSsh_parse_filename "/d/derivatives/phenotype/sub-01_T1w.nii.gz" info "/d"
  assert_equals "phenotype" "${info[derivatives]:-}" "derivatives=phenotype" || return 1
  assert_equals "NA" "${info[datatype]:-}" "derivatives/phenotype/ root has datatype NA" || return 1
  assert_equals "sub-01" "${info[sub]:-}" "derivatives/phenotype/ file parses sub-01" || return 1
  assert_equals "T1w" "${info[suffix]:-}" "derivatives/phenotype/ file parses suffix T1w" || return 1

  # Extensionless files get extension=NA.
  libBIDSsh_parse_filename "/d/README" info "/d"
  assert_equals "NA" "${info[extension]:-}" "extensionless README has extension=NA" || return 1
  assert_equals "README" "${info[suffix]:-}" "extensionless README has suffix=README" || return 1
  libBIDSsh_parse_filename "/d/sub-01/meg/sub-01_task-rest_meg" info "/d"
  assert_equals "NA" "${info[extension]:-}" "BTI *_meg dir has extension=NA" || return 1
  assert_equals "meg" "${info[suffix]:-}" "BTI *_meg dir has suffix=meg" || return 1
  assert_equals "meg" "${info[datatype]:-}" "BTI *_meg dir has datatype=meg" || return 1
  assert_equals "sub-01" "${info[sub]:-}" "BTI *_meg dir has sub-01" || return 1

  # Empty stem (e.g. '.json') must not crash with bad array subscript.
  libBIDSsh_parse_filename "/d/.json" info "/d"
  assert_equals "json" "${info[extension]:-}" "empty stem extension is json" || return 1
  assert_equals "NA" "${info[suffix]:-}" "empty stem suffix is NA" || return 1
  return 0
}

# shellcheck disable=SC2016
test_custom_entities_overrides_and_validation() {
  command -v jq >/dev/null 2>&1 || skip_test "jq not found"
  local root
  root=$(mktemp -d "${test_tmpdir}/custom_ov.XXXXXX")
  mkdir -p "${root}/c1" "${root}/c2" "${root}/ds/sub-01/anat"
  : >"${root}/ds/sub-01/anat/sub-01_bp-chest_zz-val1_T1w.nii.gz"
  printf '%s' '{"entities":[{"key":"bp","name":"bodypart"}]}' >"${root}/c1/e.json"
  printf '%s' '{"entities":[{"key":"zz","name":"custom_zz"}]}' >"${root}/c2/e.json"

  # LIBBIDSSH_CUSTOM_DIR loads custom entities and populates row values.
  local tbl
  tbl=$(LIBBIDSSH_CUSTOM_DIR="${root}/c1" libBIDSsh_parse_bids_to_table "${root}/ds")
  local -a vals=()
  libBIDSsh_table_column_to_array "$tbl" "bodypart" vals
  assert_equals "bp-chest" "${vals[*]}" "LIBBIDSSH_CUSTOM_DIR populates custom entity row value" || return 1

  # --custom-entities overrides LIBBIDSSH_CUSTOM_DIR.
  tbl=$(LIBBIDSSH_CUSTOM_DIR="${root}/c1" libBIDSsh_parse_bids_to_table --custom-entities "${root}/c2" "${root}/ds")
  libBIDSsh_table_column_to_array "$tbl" "custom_zz" vals
  assert_equals "zz-val1" "${vals[*]}" "--custom-entities overrides LIBBIDSSH_CUSTOM_DIR" || return 1
  local rc=0
  libBIDSsh_table_columns --has "bodypart" "$tbl" || rc=$?
  assert_equals "1" "$rc" "overridden LIBBIDSSH_CUSTOM_DIR column is absent" || return 1

  # Explicit missing directory or empty --custom-entities arg must fail.
  rc=0; libBIDSsh_parse_bids_to_table --custom-entities "${root}/no_such" "${root}/ds" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "missing --custom-entities dir returns 1" || return 1
  rc=0; LIBBIDSSH_CUSTOM_DIR="${root}/no_such" libBIDSsh_parse_bids_to_table "${root}/ds" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "missing LIBBIDSSH_CUSTOM_DIR returns 1" || return 1
  rc=0; libBIDSsh_parse_bids_to_table --custom-entities "" "${root}/ds" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "empty --custom-entities arg returns 1" || return 1
  rc=0; libBIDSsh_parse_bids_to_table --custom-entities 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "missing --custom-entities arg returns 1" || return 1

  # Reserved internal keys and invalid key/name chars are skipped with warning.
  mkdir -p "${root}/badkeys"
  printf '%s' '{"entities":[
    {"key":"path","name":"mypath"},
    {"key":"_key_order","name":"myorder"},
    {"key":"bp*","name":"glob_name"},
    {"key":"a b","name":"space_key"},
    {"key":"ok","name":"bad;name"},
    {"key":"ok2","name":"good_name"}
  ]}' >"${root}/badkeys/e.json"
  local err
  tbl=$(libBIDSsh_parse_bids_to_table --custom-entities "${root}/badkeys" "${root}/ds" 2>"${root}/bad.err")
  err=$(<"${root}/bad.err")
  assert_contains "Warning: skipping custom entity key 'path'" "$err" "reserved key 'path' skipped" || return 1
  assert_contains "Warning: skipping invalid custom entity key '_key_order'" "$err" "invalid key '_key_order' skipped" || return 1
  assert_contains "Warning: skipping invalid custom entity key 'bp*'" "$err" "glob key skipped" || return 1
  assert_contains "Warning: skipping invalid custom entity name 'bad;name'" "$err" "invalid name skipped" || return 1
  libBIDSsh_table_columns --has "good_name" "$tbl"
  rc=0; libBIDSsh_table_columns --has "mypath" "$tbl" || rc=$?
  assert_equals "1" "$rc" "reserved key 'path' must not add column 'mypath'" || return 1

  # Non-array .entities object must be rejected with exit 1.
  mkdir -p "${root}/badobj"
  printf '%s' '{"entities":{"a":{"key":"zz","name":"zzname"}}}' >"${root}/badobj/e.json"
  rc=0; libBIDSsh_parse_bids_to_table --custom-entities "${root}/badobj" "${root}/ds" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "non-array .entities object must return 1" || return 1

  # Custom JSON without jq must return 1 with an error naming jq.
  rc=0
  err=$(PATH="${root}/empty_path" "${BASH}" -c '
    source "$1"
    libBIDSsh_parse_bids_to_table --custom-entities "$2" "$3"
  ' _ "${test_dir}/libBIDS.sh" "${root}/c1" "${root}/ds" 2>&1 >/dev/null) || rc=$?
  assert_equals "1" "$rc" "custom JSON without jq must return 1" || return 1
  assert_contains "jq is required" "$err" "missing jq error message" || return 1
  return 0
}

test_bids_raw_and_derivative_coverage() {
  local root
  root=$(mktemp -d "${test_tmpdir}/cov.XXXXXX")
  mkdir -p "${root}/sub-01/meg/sub-01_task-rest_meg" \
    "${root}/sub-01/ieeg/sub-01_task-rest_ieeg.mefd" \
    "${root}/sub-01/anat/fake_T1w.nii.gz" \
    "${root}/derivatives/fmriprep/sub-01/anat" \
    "${root}/derivatives/fmriprep/sub-01/func"
  : >"${root}/dataset_description.json"
  : >"${root}/genetic_info.json"
  : >"${root}/sub-01/meg/sub-01_task-rest_meg/c,rfDC"
  : >"${root}/sub-01/meg/sub-01_task-rest_meg/sub-01_task-rest_meg.json"
  : >"${root}/sub-01/meg/sub-01_headshape.sfp"
  : >"${root}/sub-01/ieeg/sub-01_task-rest_ieeg.mefd/inner_ieeg.json"
  : >"${root}/sub-01/anat/fake_T1w.nii.gz/inside_T1w.nii.gz"
  ln -s "/nonexistent/git-annex/object" "${root}/sub-01/anat/sub-01_T1w.nii.gz"
  : >"${root}/derivatives/fmriprep/sub-01/anat/sub-01_from-T1w_to-MNI152_mode-image_xfm.h5"
  : >"${root}/derivatives/fmriprep/sub-01/anat/sub-01_from-T1w_to-MNI152_mode-image_xfm.txt"
  : >"${root}/derivatives/fmriprep/sub-01/anat/sub-01_hemi-L_pial.surf.gii"
  : >"${root}/derivatives/fmriprep/sub-01/anat/sub-01_hemi-L_inflated.surf.gii"
  : >"${root}/derivatives/fmriprep/sub-01/anat/sub-01_hemi-L_midthickness.surf.gii"
  : >"${root}/derivatives/fmriprep/sub-01/anat/sub-01_hemi-L_smoothwm.surf.gii"
  : >"${root}/derivatives/fmriprep/sub-01/anat/sub-01_hemi-L_sphere.surf.gii"
  : >"${root}/derivatives/fmriprep/sub-01/anat/sub-01_hemi-L_white.surf.gii"
  : >"${root}/derivatives/fmriprep/sub-01/func/sub-01_task-rest_boldref.nii.gz"
  : >"${root}/derivatives/fmriprep/sub-01/func/sub-01_task-rest_desc-confounds_timeseries.tsv"
  : >"${root}/derivatives/fmriprep/sub-01/func/sub-01_task-rest_desc-confounds_timeseries.json"
  : >"${root}/derivatives/fmriprep/sub-01/func/sub-01_task-rest_desc-MELODIC_mixing.tsv"
  : >"${root}/derivatives/fmriprep/sub-01/func/sub-01_task-rest_AROMAnoiseICs.csv"

  local tbl
  tbl=$(libBIDSsh_parse_bids_to_table "$root")
  assert_equals "43" "$(head -n 1 <<<"$tbl" | awk -F'\t' '{print NF}')" "standard header has 43 columns" || return 1
  libBIDSsh_table_columns --has "from" "$tbl"
  libBIDSsh_table_columns --has "to" "$tbl"
  libBIDSsh_table_columns --has "mode" "$tbl"

  # Raw schema additions: genetic_info, BTI *_meg dir, *_headshape.*, .mefd, broken symlink.
  assert_contains "genetic_info.json" "$tbl" "genetic_info.json matched" || return 1
  assert_contains $'meg\tNA\t'"${root}/sub-01/meg/sub-01_task-rest_meg" "$tbl" "BTI *_meg dir matched with extension=NA" || return 1
  if [[ "$tbl" == *"sub-01_task-rest_meg/sub-01_task-rest_meg.json"* ]]; then
    echo "    Assertion failed: files inside BTI *_meg dir must be pruned"
    return 1
  fi
  assert_contains $'headshape\tsfp\t'"${root}/sub-01/meg/sub-01_headshape.sfp" "$tbl" "headshape.sfp matched" || return 1
  assert_contains $'ieeg\tmefd\t'"${root}/sub-01/ieeg/sub-01_task-rest_ieeg.mefd" "$tbl" ".mefd dir matched" || return 1
  if [[ "$tbl" == *"inner_ieeg.json"* ]]; then
    echo "    Assertion failed: files inside .mefd dir must be pruned"
    return 1
  fi
  assert_contains "${root}/sub-01/anat/sub-01_T1w.nii.gz" "$tbl" "broken symlink (git-annex/DataLad) matched" || return 1
  # Non-recording directory named fake_T1w.nii.gz/ must NOT be emitted as a row.
  local fake_dir_rows
  fake_dir_rows=$(libBIDSsh_table_filter "$tbl" -e "path:${root}/sub-01/anat/fake_T1w.nii.gz" | libBIDSsh_table_row_count)
  assert_equals "0" "$fake_dir_rows" "non-recording directory fake_T1w.nii.gz/ must not be a row" || return 1

  # Derivative coverage: xfm, surf.gii, boldref, timeseries, mixing, AROMAnoiseICs.
  local xfm_row
  xfm_row=$(libBIDSsh_table_filter "$tbl" -e "extension:h5" -c "derivatives,from,to,mode,suffix,extension" | sed -n 2p)
  assert_equals $'fmriprep\tfrom-T1w\tto-MNI152\tmode-image\txfm\th5' "$xfm_row" "derivative xfm.h5 entities parsed" || return 1
  assert_equals "6" "$(libBIDSsh_table_filter "$tbl" -e "extension:surf.gii" | libBIDSsh_table_row_count)" \
    "all 6 surface suffixes (.surf.gii) matched" || return 1
  assert_equals "1" "$(libBIDSsh_table_filter "$tbl" -e "suffix:boldref" | libBIDSsh_table_row_count)" "boldref matched" || return 1
  assert_equals "2" "$(libBIDSsh_table_filter "$tbl" -e "suffix:timeseries" | libBIDSsh_table_row_count)" "timeseries matched" || return 1
  assert_equals "1" "$(libBIDSsh_table_filter "$tbl" -e "suffix:mixing" | libBIDSsh_table_row_count)" "mixing matched" || return 1
  assert_equals "1" "$(libBIDSsh_table_filter "$tbl" -e "suffix:AROMAnoiseICs" | libBIDSsh_table_row_count)" "AROMAnoiseICs matched" || return 1

  # Real bids-examples checks: genetics_ukbb genetic_info.json + ds000001-fmriprep derivatives.
  local gen_tbl fmri_tbl
  gen_tbl=$(libBIDSsh_parse_bids_to_table "${bids_examples}/genetics_ukbb")
  assert_equals "1" "$(libBIDSsh_table_filter "$gen_tbl" -e "suffix:genetic_info" | libBIDSsh_table_row_count)" \
    "genetics_ukbb genetic_info.json matched" || return 1
  fmri_tbl=$(libBIDSsh_parse_bids_to_table --no-bidsignore "${bids_examples}/ds000001-fmriprep")
  assert_equals "48" "$(libBIDSsh_table_filter "$fmri_tbl" -e "suffix:xfm" | libBIDSsh_table_row_count)" \
    "ds000001-fmriprep xfm files matched" || return 1
  assert_equals "24" "$(libBIDSsh_table_filter "$fmri_tbl" -e "suffix:timeseries" | libBIDSsh_table_row_count)" \
    "ds000001-fmriprep timeseries files matched" || return 1

  # Empty (0-file) dataset, leading '-' path via '--', and path with spaces/[1].
  local empty_ds="${root}/empty_ds"
  mkdir -p "$empty_ds"
  local empty_tbl
  empty_tbl=$(libBIDSsh_parse_bids_to_table "$empty_ds")
  assert_equals "0" "$(libBIDSsh_table_row_count "$empty_tbl")" "0-file dataset returns header-only" || return 1

  local dash_parent="${root}/dash_parent"
  mkdir -p "${dash_parent}/-dash_ds/sub-01/anat" "${dash_parent}/sp [1]/sub-01/anat"
  : >"${dash_parent}/-dash_ds/sub-01/anat/sub-01_T1w.nii.gz"
  : >"${dash_parent}/sp [1]/sub-01/anat/sub-01_T1w.nii.gz"
  local dash_cnt sp_cnt
  dash_cnt=$(cd "$dash_parent" && libBIDSsh_parse_bids_to_table -- -dash_ds | libBIDSsh_table_row_count)
  assert_equals "1" "$dash_cnt" "-- allows leading '-' dataset directory" || return 1
  sp_cnt=$(libBIDSsh_parse_bids_to_table "${dash_parent}/sp [1]" | libBIDSsh_table_row_count)
  assert_equals "1" "$sp_cnt" "dataset path with spaces and '[1]' parses cleanly" || return 1

  # Parser error paths and --help.
  local out rc
  out=$(libBIDSsh_parse_bids_to_table --help)
  assert_contains "Usage: libBIDS.sh" "$out" "parse_bids_to_table --help works" || return 1
  rc=0; libBIDSsh_parse_bids_to_table 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "parse_bids_to_table with 0 args returns 1" || return 1
  rc=0; libBIDSsh_parse_bids_to_table "${root}/nonexistent" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "parse_bids_to_table nonexistent dir returns 1" || return 1
  rc=0; libBIDSsh_parse_bids_to_table --unknown-flag "$empty_ds" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "parse_bids_to_table unknown flag returns 1" || return 1
  rc=0; libBIDSsh_parse_bids_to_table "$empty_ds" "$empty_ds" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "parse_bids_to_table extra arg returns 1" || return 1
  return 0
}

test_json_sidecar_exact_and_inheritance() {
  # Exact-stem join bug repros: nested derivatives with same innermost pipeline,
  # unrecognized tokens (foo-1 vs foo-2), pre-filtered table, unmatched JSON,
  # and shared multi-file DWI sidecar.
  local root
  root=$(mktemp -d "${test_tmpdir}/json_join.XXXXXX")
  mkdir -p \
    "${root}/derivatives/a/derivatives/b/sub-01/anat" \
    "${root}/derivatives/c/derivatives/b/sub-01/anat" \
    "${root}/sub-01/anat" "${root}/sub-01/dwi"
  local f
  for f in \
    derivatives/a/derivatives/b/sub-01/anat/sub-01_T1w.nii.gz \
    derivatives/a/derivatives/b/sub-01/anat/sub-01_T1w.json \
    derivatives/c/derivatives/b/sub-01/anat/sub-01_T1w.nii.gz \
    derivatives/c/derivatives/b/sub-01/anat/sub-01_T1w.json \
    sub-01/anat/sub-01_foo-1_T1w.nii.gz \
    sub-01/anat/sub-01_foo-1_T1w.json \
    sub-01/anat/sub-01_foo-2_T1w.nii.gz \
    sub-01/anat/sub-01_foo-2_T1w.json \
    sub-01/anat/orphan_T1w.json \
    sub-01/dwi/sub-01_dwi.nii.gz \
    sub-01/dwi/sub-01_dwi.bval \
    sub-01/dwi/sub-01_dwi.bvec \
    sub-01/dwi/sub-01_dwi.json; do
    : >"${root}/${f}"
  done

  local tbl linked jp
  tbl=$(libBIDSsh_parse_bids_to_table "$root")
  linked=$(libBIDSsh_table_link_json "$tbl")

  jp=$(libBIDSsh_table_filter "$linked" -e "path:${root}/derivatives/a/derivatives/b/sub-01/anat/sub-01_T1w.nii.gz" -c json_path | sed -n 2p)
  assert_equals "${root}/derivatives/a/derivatives/b/sub-01/anat/sub-01_T1w.json" "$jp" \
    "nested derivative a/b gets its own JSON sidecar" || return 1
  jp=$(libBIDSsh_table_filter "$linked" -e "path:${root}/derivatives/c/derivatives/b/sub-01/anat/sub-01_T1w.nii.gz" -c json_path | sed -n 2p)
  assert_equals "${root}/derivatives/c/derivatives/b/sub-01/anat/sub-01_T1w.json" "$jp" \
    "nested derivative c/b gets its own JSON sidecar" || return 1
  jp=$(libBIDSsh_table_filter "$linked" -e "path:${root}/sub-01/anat/sub-01_foo-1_T1w.nii.gz" -c json_path | sed -n 2p)
  assert_equals "${root}/sub-01/anat/sub-01_foo-1_T1w.json" "$jp" "unrecognized foo-1 keeps own JSON" || return 1
  jp=$(libBIDSsh_table_filter "$linked" -e "path:${root}/sub-01/anat/sub-01_foo-2_T1w.nii.gz" -c json_path | sed -n 2p)
  assert_equals "${root}/sub-01/anat/sub-01_foo-2_T1w.json" "$jp" "unrecognized foo-2 keeps own JSON" || return 1
  jp=$(libBIDSsh_table_filter "$linked" -e "path:${root}/sub-01/anat/orphan_T1w.json" -c json_path | sed -n 2p)
  assert_equals "${root}/sub-01/anat/orphan_T1w.json" "$jp" "unmatched JSON row kept with own json_path" || return 1
  assert_equals "3" "$(libBIDSsh_table_filter "$linked" -e "json_path:${root}/sub-01/dwi/sub-01_dwi.json" | libBIDSsh_table_row_count)" \
    "shared dwi.json links to nii.gz, bval, and bvec" || return 1

  # Pre-filtered table missing entity columns still joins by exact stem.
  local slim
  slim=$(libBIDSsh_table_filter "$tbl" -c "subject,extension,path" | libBIDSsh_table_link_json)
  jp=$(libBIDSsh_table_filter "$slim" -e "path:${root}/sub-01/anat/sub-01_foo-1_T1w.nii.gz" -c json_path | sed -n 2p)
  assert_equals "${root}/sub-01/anat/sub-01_foo-1_T1w.json" "$jp" "pre-filtered table joins by exact stem" || return 1

  # Missing required columns error + gawk --posix stderr append preservation.
  local errlog="${root}/append.err"
  printf 'KEEP_LOG\n' >"$errlog"
  local rc=0
  if command -v gawk >/dev/null 2>&1; then
    local awkdir="${root}/posix_awk"
    mkdir -p "$awkdir"
    printf '#!/bin/sh\nexec gawk --posix "$@"\n' >"${awkdir}/awk"
    chmod +x "${awkdir}/awk"
    PATH="${awkdir}:${PATH}" libBIDSsh_table_link_json $'subject\nsub-01' >/dev/null 2>>"$errlog" || rc=$?
  else
    libBIDSsh_table_link_json $'subject\nsub-01' >/dev/null 2>>"$errlog" || rc=$?
  fi
  assert_equals "1" "$rc" "missing extension/path returns 1" || return 1
  assert_contains "KEEP_LOG" "$(<"$errlog")" "gawk --posix error must not truncate appended stderr log" || return 1
  assert_contains "Required columns" "$(<"$errlog")" "error mentions required columns" || return 1

  # BIDS Inheritance Principle (--inherit, resolve_sidecars, load_inherited).
  local inh="${test_tmpdir}/inherit_ds"
  mkdir -p "${inh}/sub-01/func" "${inh}/sub-02/func" "${inh}/derivatives/prep/sub-01/func"
  printf '%s\n' '{"A": "root_bold", "B": "root_bold", "C": "root_bold"}' >"${inh}/bold.json"
  printf '%s\n' '{"B": "root_task", "C": "root_task", "TaskName": "rest"}' >"${inh}/task-rest_bold.json"
  printf '%s\n' '{"C": "sub01_task"}' >"${inh}/sub-01/sub-01_task-rest_bold.json"
  printf '%s\n' '{"RepetitionTime": 1.5}' >"${inh}/sub-01/func/sub-01_task-rest_run-1_bold.json"
  : >"${inh}/sub-01/func/sub-01_task-rest_run-1_bold.nii.gz"
  : >"${inh}/sub-01/func/sub-01_task-rest_run-2_bold.nii.gz"
  : >"${inh}/sub-02/func/sub-02_task-rest_bold.nii.gz"
  : >"${inh}/derivatives/prep/sub-01/func/sub-01_task-rest_bold.nii.gz"
  printf '%s\n' '{"DerivOnly": true}' >"${inh}/derivatives/prep/bold.json"

  local inh_tbl inh_linked
  inh_tbl=$(libBIDSsh_parse_bids_to_table "$inh")
  inh_linked=$(libBIDSsh_table_link_json --inherit "$inh_tbl")
  jp=$(libBIDSsh_table_filter "$inh_linked" -e "path:${inh}/sub-01/func/sub-01_task-rest_run-1_bold.nii.gz" -c json_path | sed -n 2p)
  assert_equals "${inh}/sub-01/func/sub-01_task-rest_run-1_bold.json" "$jp" "--inherit prefers exact stem match" || return 1
  jp=$(libBIDSsh_table_filter "$inh_linked" -e "path:${inh}/sub-01/func/sub-01_task-rest_run-2_bold.nii.gz" -c json_path | sed -n 2p)
  assert_equals "${inh}/sub-01/sub-01_task-rest_bold.json" "$jp" "--inherit picks deepest ancestor sidecar" || return 1
  jp=$(libBIDSsh_table_filter "$inh_linked" -e "path:${inh}/sub-02/func/sub-02_task-rest_bold.nii.gz" -c json_path | sed -n 2p)
  assert_equals "${inh}/task-rest_bold.json" "$jp" "--inherit picks more-specific root sidecar" || return 1
  jp=$(libBIDSsh_table_filter "$inh_linked" -e "path:${inh}/derivatives/prep/sub-01/func/sub-01_task-rest_bold.nii.gz" -c json_path | sed -n 2p)
  assert_equals "${inh}/derivatives/prep/bold.json" "$jp" "--inherit isolates derivative pipeline root" || return 1

  # Real bids-examples/ds001: --inherit resolves root task-balloonanalogrisktask_bold.json.
  local ds1_inh
  ds1_inh=$(libBIDSsh_parse_bids_to_table "${bids_examples}/ds001" |
    libBIDSsh_table_link_json --inherit |
    libBIDSsh_table_filter -e "suffix:bold" -e "extension:nii.gz")
  assert_equals "0" "$(libBIDSsh_table_filter "$ds1_inh" -e "json_path:NA" | libBIDSsh_table_row_count)" \
    "ds001: all BOLD files inherit root JSON with --inherit" || return 1

  # Regression: --inherit must NOT link root sidecar onto non-inheritable phenotype/ table.
  mkdir -p "${inh}/phenotype"
  : >"${inh}/phenotype/bold.tsv"
  inh_tbl=$(libBIDSsh_parse_bids_to_table "$inh")
  inh_linked=$(libBIDSsh_table_link_json --inherit "$inh_tbl")
  jp=$(libBIDSsh_table_filter "$inh_linked" -e "path:${inh}/phenotype/bold.tsv" -c json_path | sed -n 2p)
  assert_equals "NA" "$jp" "--inherit must not link root bold.json onto phenotype/bold.tsv" || return 1
  local -a pheno_sc=()
  libBIDSsh_json_resolve_sidecars "${inh}/phenotype/bold.tsv" "$inh" pheno_sc
  assert_equals "0" "${#pheno_sc[@]}" "resolve_sidecars returns 0 sidecars for phenotype/bold.tsv" || return 1

  # libBIDSsh_json_resolve_sidecars ordering (shallowest -> deepest) + derivative boundary.
  local -a sidecars=()
  libBIDSsh_json_resolve_sidecars "${inh}/sub-01/func/sub-01_task-rest_run-1_bold.nii.gz" "$inh" sidecars
  assert_equals "4" "${#sidecars[@]}" "resolve_sidecars finds all 4 inheritance levels" || return 1
  assert_equals "${inh}/bold.json" "${sidecars[0]}" "sidecar[0] is root bold.json" || return 1
  assert_equals "${inh}/task-rest_bold.json" "${sidecars[1]}" "sidecar[1] is root task-rest_bold.json" || return 1
  assert_equals "${inh}/sub-01/sub-01_task-rest_bold.json" "${sidecars[2]}" "sidecar[2] is sub-01 sidecar" || return 1
  assert_equals "${inh}/sub-01/func/sub-01_task-rest_run-1_bold.json" "${sidecars[3]}" "sidecar[3] is exact sidecar" || return 1

  libBIDSsh_json_resolve_sidecars "${inh}/derivatives/prep/sub-01/func/sub-01_task-rest_bold.nii.gz" "$inh" sidecars
  assert_equals "1" "${#sidecars[@]}" "derivative resolve_sidecars stops at pipeline root" || return 1
  assert_equals "${inh}/derivatives/prep/bold.json" "${sidecars[0]}" "derivative sidecar is prep/bold.json" || return 1

  rc=0; libBIDSsh_json_resolve_sidecars "/outside/sub-01_T1w.nii.gz" "$inh" sidecars 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "resolve_sidecars outside root returns 1" || return 1
  assert_contains "Usage: libBIDSsh_json_resolve_sidecars" "$(libBIDSsh_json_resolve_sidecars --help)" \
    "resolve_sidecars --help works" || return 1

  # libBIDSsh_json_load_inherited root-to-leaf merge (synthetic + real volume_timing).
  if command -v jq >/dev/null 2>&1; then
    declare -A meta=([stale]="x")
    libBIDSsh_json_load_inherited "${inh}/sub-01/func/sub-01_task-rest_run-1_bold.nii.gz" "$inh" meta
    assert_equals "string:root_bold" "${meta[A]:-}" "inherited A from root bold.json" || return 1
    assert_equals "string:root_task" "${meta[B]:-}" "B overridden by root task-rest_bold.json" || return 1
    assert_equals "string:sub01_task" "${meta[C]:-}" "C overridden by sub-01 sidecar" || return 1
    assert_equals "number:1.5" "${meta[RepetitionTime]:-}" "RepetitionTime from exact sidecar" || return 1
    assert_equals "NA" "${meta[stale]:-NA}" "stale key cleared" || return 1

    # No matching sidecars clears target array and returns 0.
    : >"${inh}/sub-01/anat_only_T2w.nii.gz"
    libBIDSsh_json_load_inherited "${inh}/sub-01/anat_only_T2w.nii.gz" "$inh" meta
    assert_equals "0" "${#meta[@]}" "no sidecars clears target array" || return 1

    # Real volume_timing dataset: merges TaskName (root) + RepetitionTime (local).
    local vt="${bids_examples}/volume_timing"
    libBIDSsh_json_load_inherited "${vt}/sub-01/func/sub-01_task-rest_acq-dense_bold.nii.gz" "$vt" meta
    assert_equals "string:rest" "${meta[TaskName]:-}" "volume_timing inherits TaskName from root" || return 1
    assert_contains "number:1" "${meta[RepetitionTime]:-}" "volume_timing keeps local RepetitionTime" || return 1

    # Regression: 0-byte root JSON + 2-doc JSONL leaf pair must be rejected (exit 1).
    local bad_inh="${test_tmpdir}/bad_inh_pair"
    mkdir -p "${bad_inh}/sub-01/func"
    : >"${bad_inh}/bold.json"
    printf '%s\n%s\n' '{"a": 1}' '{"b": 2}' >"${bad_inh}/sub-01/func/sub-01_task-rest_bold.json"
    : >"${bad_inh}/sub-01/func/sub-01_task-rest_bold.nii.gz"
    meta=([stale]="1")
    rc=0; libBIDSsh_json_load_inherited "${bad_inh}/sub-01/func/sub-01_task-rest_bold.nii.gz" "$bad_inh" meta 2>/dev/null || rc=$?
    assert_equals "1" "$rc" "0-byte + multi-doc JSON pair must return 1" || return 1
    assert_equals "0" "${#meta[@]}" "0-byte + multi-doc error clears target array" || return 1

    assert_contains "Usage: libBIDSsh_json_load_inherited" "$(libBIDSsh_json_load_inherited --help)" \
      "json_load_inherited --help works" || return 1
  fi
  return 0
}

test_json_empty_and_multidoc_errors() {
  command -v jq >/dev/null 2>&1 || skip_test "jq not found"
  local dir rc
  dir="$(mktemp -d "${test_tmpdir}/json_edge.XXXXXX")"
  : >"${dir}/zero.json"
  printf '%s\n%s\n' '{"a": 1}' '{"b": 2}' >"${dir}/jsonl.json"
  printf '%s\n' '{}' >"${dir}/empty_obj.json"
  printf '%s\n' 'true' >"${dir}/top_bool.json"
  printf '%s\n' 'null' >"${dir}/top_null.json"
  printf '%s\n' '"hello"' >"${dir}/top_str.json"
  printf '%s\n' '42' >"${dir}/top_num.json"

  declare -A data=([stale]="1")
  rc=0; libBIDSsh_json_to_associative_array "${dir}/zero.json" data 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "0-byte empty JSON file must return 1" || return 1
  assert_equals "0" "${#data[@]}" "0-byte error clears array" || return 1

  data=([stale]="1")
  rc=0; libBIDSsh_json_to_associative_array "${dir}/jsonl.json" data 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "multi-doc JSONL must return 1" || return 1
  assert_equals "0" "${#data[@]}" "multi-doc error clears array" || return 1

  # Valid empty object {} returns 0 with 0 keys (and works under set -u on Bash 4.3).
  data=([stale]="1")
  libBIDSsh_json_to_associative_array "${dir}/empty_obj.json" data
  assert_equals "0" "${#data[@]}" "valid empty JSON object gives 0 keys and rc=0" || return 1

  local f
  for f in top_bool.json top_null.json top_str.json top_num.json; do
    rc=0; libBIDSsh_json_to_associative_array "${dir}/${f}" data 2>/dev/null || rc=$?
    assert_equals "1" "$rc" "top-level non-object ${f} must return 1" || return 1
  done

  rc=0; libBIDSsh_json_to_associative_array "${dir}/missing.json" data 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "missing JSON file returns 1" || return 1
  rc=0; libBIDSsh_json_to_associative_array 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "0 args returns 1" || return 1
  rc=0; libBIDSsh_json_to_associative_array "${dir}/empty_obj.json" data extra 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "extra arg returns 1" || return 1
  assert_contains "Usage: libBIDSsh_json_to_associative_array" "$(libBIDSsh_json_to_associative_array --help)" \
    "json_to_associative_array --help works" || return 1
  return 0
}

test_bidsignore_edge_cases_and_symlinks() {
  # Direct _libBIDSsh_compile_bidsignore_line tests: POSIX classes, escaped ],
  # negated bracket excluding '/', escaped trailing space, double trailing '/',
  # comments, leading escapes, and CRLF.
  _LIBBIDSSH_BIDSIGNORE_REGEX=()
  _LIBBIDSSH_BIDSIGNORE_NEG=()
  _LIBBIDSSH_BIDSIGNORE_HAS_USER_NEG=0
  local p
  for p in '# comment' '\#literal_hash' '\!literal_bang' '[[:digit:].].txt' \
    '[[:digit:]*].dat' 'a[\]]b' 'a[!b]c' $'crlf_hit\r' 'trail_esc\ ' 'trail_bs\\ ' 'dblslash//'; do
    _libBIDSsh_compile_bidsignore_line "$p" 1
  done
  _chk_ign() {
    local got=1
    if _libBIDSsh_path_is_ignored "$1"; then got=0; fi
    assert_equals "$2" "$got" "$3"
  }
  _chk_ign "# comment" 1 "comment line ignored" || return 1
  _chk_ign "#literal_hash" 0 "escaped leading #" || return 1
  _chk_ign "!literal_bang" 0 "escaped leading !" || return 1
  _chk_ign "5.txt" 0 "[[:digit:].] matches digit" || return 1
  _chk_ign "..txt" 0 "[[:digit:].] matches literal dot" || return 1
  _chk_ign "\\.txt" 1 "[[:digit:].] must not match backslash" || return 1
  _chk_ign "7.dat" 0 "[[:digit:]*] matches digit" || return 1
  _chk_ign "*.dat" 0 "[[:digit:]*] matches literal star" || return 1
  _chk_ign "a]b" 0 "escaped \\] inside brackets matches ']'" || return 1
  _chk_ign "aXc" 0 "negated [!b] matches 'X'" || return 1
  _chk_ign "a/c" 1 "negated [!b] must never match '/'" || return 1
  _chk_ign "crlf_hit" 0 "CRLF trailing \\r stripped" || return 1
  _chk_ign "trail_esc " 0 "odd-backslash escaped trailing space kept" || return 1
  _chk_ign "trail_esc" 1 "odd-backslash pattern requires trailing space" || return 1
  _chk_ign "trail_bs\\" 0 "even-backslash strips trailing space and keeps literal \\" || return 1
  _chk_ign "dblslash/file" 0 "double trailing slash matches directory contents" || return 1
  _chk_ign "dblslash" 1 "double trailing slash is directory-only" || return 1

  # Dot-directory negation in .bidsignore and /docs/, /logs/ default ignores.
  local root
  root=$(mktemp -d "${test_tmpdir}/ign_edge.XXXXXX")
  mkdir -p "${root}/.hidden" "${root}/docs" "${root}/logs" "${root}/sub-01/anat"
  : >"${root}/.hidden/sub-01_T1w.nii.gz"
  : >"${root}/docs/sub-01_T1w.json"
  : >"${root}/logs/sub-01_T1w.json"
  : >"${root}/sub-01/anat/sub-01_T1w.nii.gz"

  local tbl
  tbl=$(libBIDSsh_parse_bids_to_table "$root")
  assert_equals "1" "$(libBIDSsh_table_row_count "$tbl")" "default drops .hidden/, docs/, logs/" || return 1

  tbl=$(libBIDSsh_parse_bids_to_table --no-bidsignore "$root")
  assert_equals "4" "$(libBIDSsh_table_row_count "$tbl")" "--no-bidsignore keeps .hidden/, docs/, logs/" || return 1

  printf '%s\n' '!.hidden/sub-01_T1w.nii.gz' >"${root}/.bidsignore"
  tbl=$(libBIDSsh_parse_bids_to_table "$root")
  assert_equals "2" "$(libBIDSsh_table_row_count "$tbl")" "dot-dir negation re-includes .hidden file" || return 1
  assert_contains ".hidden/sub-01_T1w.nii.gz" "$tbl" "re-included hidden file present" || return 1

  # Symlinked subdirectory inside dataset with relative table vs absolute bidspath.
  local base ext ds
  base=$(mktemp -d "${test_tmpdir}/ign_sym.XXXXXX")
  ext="${base}/external_anat"
  ds="${base}/ds"
  mkdir -p "$ext" "${ds}/sub-01"
  : >"${ext}/sub-01_T1w.nii.gz"
  ln -s "$ext" "${ds}/sub-01/anat"
  printf '%s\n' 'sub-01/anat/*' >"${ds}/.bidsignore"
  local rel_raw err applied
  rel_raw=$(cd "$base" && libBIDSsh_parse_bids_to_table --no-bidsignore "ds")
  applied=$(cd "$base" && libBIDSsh_table_apply_bidsignore "$rel_raw" "$ds" 2>"${base}/sym.err")
  err=$(<"${base}/sym.err")
  assert_equals "" "$err" "symlinked subdir relative table vs abs root produces no warning" || return 1
  assert_equals "0" "$(libBIDSsh_table_row_count "$applied")" "sub-01/anat/* drops symlinked subdir row" || return 1

  # apply_bidsignore flags, blank lines, and error handling.
  local with_blanks="${rel_raw}"$'\n\n'
  applied=$(cd "$base" && libBIDSsh_apply_bidsignore "$with_blanks" "$ds" --no-default-ignores 2>"${base}/sym.err")
  assert_equals "" "$(<"${base}/sym.err")" "trailing blank lines produce no warning" || return 1
  assert_equals "0" "$(libBIDSsh_table_row_count "$applied")" "--no-default-ignores still honors .bidsignore" || return 1

  local rc=0
  libBIDSsh_apply_bidsignore "$rel_raw" "${base}/no_such" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "apply_bidsignore nonexistent dir returns 1" || return 1
  rc=0; libBIDSsh_apply_bidsignore "$rel_raw" "" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "apply_bidsignore empty dir returns 1" || return 1
  rc=0; libBIDSsh_apply_bidsignore $'subject\nsub-01' "$ds" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "apply_bidsignore missing path column returns 1" || return 1
  rc=0; libBIDSsh_apply_bidsignore "$rel_raw" "$ds" --bogus 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "apply_bidsignore unknown flag returns 1" || return 1
  assert_contains "Usage: libBIDSsh_apply_bidsignore" "$(libBIDSsh_apply_bidsignore --help)" \
    "apply_bidsignore --help works" || return 1
  return 0
}

test_uniform_api_and_pipelines() {
  # End-to-end Unix pipeline using uniform libBIDSsh_table_* aliases and stdin.
  local count
  count=$(libBIDSsh_parse_bids_to_table "${bids_examples}/ds001" |
    libBIDSsh_table_link_json --inherit |
    libBIDSsh_table_drop_na_columns |
    libBIDSsh_table_filter -e "suffix:bold" -e "extension:nii.gz" |
    libBIDSsh_table_apply_bidsignore "${bids_examples}/ds001" |
    libBIDSsh_table_row_count)
  assert_equals "48" "$count" "end-to-end piped pipeline returns 48 ds001 BOLD files" || return 1

  # Explicit '-' stdin across table functions.
  local tbl=$'subject\tsession\tsuffix\tpath\nsub-01\tNA\tT1w\ta.b+c[1]\nsub-010\tNA\tT1w\taXbYc1\n\n'
  assert_equals "2" "$(printf '%s' "$tbl" | libBIDSsh_table_row_count -)" "row_count with '-' skips blank lines" || return 1
  assert_equals "0" "$(libBIDSsh_table_row_count "")" "row_count of empty string is 0" || return 1
  assert_equals "0" "$(libBIDSsh_table_row_count $'a\tb')" "row_count of header-only is 0" || return 1
  assert_equals $'subject\tsession\tsuffix\tpath' "$(printf '%s' "$tbl" | libBIDSsh_table_columns - | paste -sd$'\t')" \
    "table_columns lists header names via '-'" || return 1
  printf '%s' "$tbl" | libBIDSsh_table_columns --has "subject"
  local rc=0
  printf '%s' "$tbl" | libBIDSsh_table_columns --has "missing_col" || rc=$?
  assert_equals "1" "$rc" "table_columns --has returns 1 for missing column" || return 1

  # table_filter: -e/--equals fixed-string match, long options, repeated -c/-d,
  # numeric indices, blank-line skipping, and error rejections.
  local out
  out=$(printf '%s' "$tbl" | libBIDSsh_table_filter - -e "subject:sub-01" -e "path:a.b+c[1]" --columns "subject" --columns "path")
  assert_equals $'subject\tpath\nsub-01\ta.b+c[1]' "$out" "-e exact match treats regex metachars literally and repeated --columns appends" || return 1
  out=$(libBIDSsh_table_filter "$tbl" --equals "subject:sub-01" --invert --columns "1,3")
  assert_equals $'subject\tsuffix\nsub-010\tT1w' "$out" "--equals + --invert + numeric indices + skips trailing blanks" || return 1
  assert_equals "" "$(libBIDSsh_table_filter "")" "table_filter on empty string outputs empty" || return 1
  rc=0; libBIDSsh_table_filter "$tbl" -c "" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "table_filter rejects empty -c" || return 1
  rc=0; libBIDSsh_table_filter "$tbl" -d "" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "table_filter rejects empty -d" || return 1
  rc=0; libBIDSsh_table_filter "$tbl" -e $'subject:a\nb' 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "table_filter rejects multiline -e" || return 1
  rc=0; libBIDSsh_table_filter "$tbl" --bogus 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "table_filter rejects unknown flag" || return 1
  assert_contains "Usage: libBIDSsh_table_filter" "$(libBIDSsh_table_filter --help)" "table_filter --help works" || return 1

  # drop_na_columns / table_drop_na_columns: empty input, all-NA, extra arg.
  assert_equals "" "$(libBIDSsh_table_drop_na_columns "")" "drop_na_columns on empty string outputs empty" || return 1
  assert_equals "" "$(libBIDSsh_table_drop_na_columns $'a\tb\nNA\tNA')" "drop_na_columns on all-NA outputs empty" || return 1
  rc=0; libBIDSsh_drop_na_columns "$tbl" extra 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "drop_na_columns rejects extra arg" || return 1
  rc=0; libBIDSsh_drop_na_columns --bogus 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "drop_na_columns rejects unknown flag" || return 1

  # table_column_to_array: unique=false, exclude_NA=false, numeric index,
  # backslash column name, stdin ('-' and redirected), reserved prefix, strict bools.
  local -a vals=()
  local ctbl=$'subject\ta\\tb\nsub-01\tNA\nsub-01\tv1\nsub-02\tv1'
  libBIDSsh_table_column_to_array "$ctbl" "subject" vals false true
  assert_equals "sub-01 sub-01 sub-02" "${vals[*]}" "unique=false keeps duplicates" || return 1
  libBIDSsh_table_column_to_array "$ctbl" 'a\tb' vals true false
  assert_equals "NA v1" "${vals[*]}" "backslash column resolved via ENVIRON and exclude_NA=false keeps NA" || return 1
  libBIDSsh_table_column_to_array "$ctbl" "1" vals true true
  assert_equals "sub-01 sub-02" "${vals[*]}" "valid 1-based numeric index works" || return 1
  libBIDSsh_table_column_to_array - "subject" vals false true <<<"$ctbl"
  assert_equals "sub-01 sub-01 sub-02" "${vals[*]}" "column_to_array '-' stdin works" || return 1
  libBIDSsh_table_column_to_array "subject" vals < <(printf '%s\n' "$ctbl")
  assert_equals "sub-01 sub-02" "${vals[*]}" "column_to_array piped stdin (2 args) works" || return 1
  libBIDSsh_table_column_to_array "subject" vals false < <(printf '%s\n' "$ctbl")
  assert_equals "sub-01 sub-01 sub-02" "${vals[*]}" "column_to_array piped stdin (3 args) works" || return 1
  rc=0; libBIDSsh_table_column_to_array "$ctbl" "subject" vals yes true 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "column_to_array rejects invalid boolean 'yes'" || return 1
  rc=0; libBIDSsh_table_column_to_array "$ctbl" "subject" vals true 1 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "column_to_array rejects invalid boolean '1'" || return 1
  rc=0; libBIDSsh_table_column_to_array "$ctbl" "subject" vals true true extra 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "column_to_array rejects extra 6th arg" || return 1
  local -a _libbidssh_c2a_bad=()
  rc=0; libBIDSsh_table_column_to_array "$ctbl" "subject" _libbidssh_c2a_bad 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "column_to_array refuses _libbidssh_c2a_ prefix" || return 1

  # table_iterator: version sort, numeric sort index, first duplicate wins,
  # --reverse, --no-sort, --no-sort --reverse, --var (small + >8192B), reset,
  # exit 1 (EOF) vs exit 2 (errors), and sort failure propagation.
  local itbl=$'run\tsubject\nrun-10\tsub-02\nrun-2\tsub-01\nrun-1\tsub-03'
  declare -A row=()
  local seq=""
  while libBIDSsh_table_iterator "$itbl" row "run"; do seq+="${row[run]} "; done
  assert_equals "run-1 run-2 run-10 " "$seq" "iterator uses version sort (run-2 < run-10)" || return 1

  seq=""
  while libBIDSsh_table_iterator "$itbl" row "2"; do seq+="${row[subject]} "; done
  assert_equals "sub-01 sub-02 sub-03 " "$seq" "iterator supports 1-based numeric sort index" || return 1

  seq=""
  while libBIDSsh_table_iterator "$itbl" row --no-sort; do seq+="${row[run]} "; done
  assert_equals "run-10 run-2 run-1 " "$seq" "--no-sort keeps original table order" || return 1

  seq=""
  while libBIDSsh_table_iterator "$itbl" row --no-sort --reverse; do seq+="${row[run]} "; done
  assert_equals "run-1 run-2 run-10 " "$seq" "--no-sort --reverse reverses original order" || return 1

  # Duplicate header: first column wins.
  local duptbl=$'subject\tsubject\nfirst\tsecond'
  libBIDSsh_table_iterator "$duptbl" row "subject"
  assert_equals "first" "${row[subject]}" "iterator first duplicate header wins" || return 1
  libBIDSsh_table_iterator_reset row

  # --var mode (small and >8192-byte table) + table_iterator_reset clears state.
  seq=""
  while libBIDSsh_table_iterator --var itbl row "run"; do
    seq+="${row[run]} "
    [[ "${row[run]}" == "run-1" ]] && break
  done
  assert_equals "1" "${_LIBBIDSSH_ITER_POS[row]:-0}" "cursor saved after break" || return 1
  libBIDSsh_table_iterator_reset row
  assert_equals "MISSING" "${_LIBBIDSSH_ITER_POS[row]:-MISSING}" "iterator_reset clears _LIBBIDSSH_ITER_* state" || return 1
  seq=""
  while libBIDSsh_table_iterator --var itbl row "run"; do seq+="${row[run]} "; done
  assert_equals "run-1 run-2 run-10 " "$seq" "--var restarts from row 0 after reset" || return 1

  local bigtbl=$'id\tpad\n' pad
  printf -v pad '%0100d' 0
  local k
  for ((k = 1; k <= 100; k++)); do bigtbl+="${k}"$'\t'"${pad}"$'\n'; done
  local big_n=0
  while libBIDSsh_table_iterator --var bigtbl row --no-sort; do big_n=$((big_n + 1)); done
  assert_equals "100" "$big_n" "--var iterates >8192-byte table cleanly" || return 1

  # Regression: --var unset variable under set -u returns 1 (EOF), same-name and
  # declare -A table_var return 2 (error), and equal-length >8192B overwrite restarts.
  unset unset_iter_tbl 2>/dev/null || true
  rc=0; libBIDSsh_table_iterator --var unset_iter_tbl row || rc=$?
  assert_equals "1" "$rc" "--var unset variable under set -u returns 1 (EOF)" || return 1
  rc=0; libBIDSsh_table_iterator --var row row 2>/dev/null || rc=$?
  assert_equals "2" "$rc" "--var with same table_var and arr_ref returns 2" || return 1
  declare -A assoc_tbl=([k]="v")
  rc=0; libBIDSsh_table_iterator --var assoc_tbl row 2>/dev/null || rc=$?
  assert_equals "2" "$rc" "--var with declare -A table_var returns 2" || return 1
  assert_equals "v" "${assoc_tbl[k]}" "--var rejects declare -A without mutating it" || return 1
  rc=0; libBIDSsh_table_iterator --var _libbidssh_eq_bad row 2>/dev/null || rc=$?
  assert_equals "2" "$rc" "--var with reserved _libbidssh_eq_ prefix returns 2" || return 1

  local eq_t1=$'subject\tpad\n' eq_t2=$'subject\tpad\n' eq_row
  for ((k = 1; k <= 500; k++)); do
    printf -v eq_row 'sub-A%03d\t0123456789abcdef\n' "$k"
    eq_t1+="$eq_row"
    printf -v eq_row 'sub-B%03d\t0123456789abcdef\n' "$k"
    eq_t2+="$eq_row"
  done
  assert_equals "${#eq_t1}" "${#eq_t2}" "equal-length >8192B test tables match in size" || return 1
  libBIDSsh_table_iterator --var eq_t1 row --no-sort
  assert_equals "sub-A001" "${row[subject]}" "first row of eq_t1 is sub-A001" || return 1
  eq_t1="$eq_t2"
  libBIDSsh_table_iterator --var eq_t1 row --no-sort
  assert_equals "sub-B001" "${row[subject]}" "overwriting >8192B --var with equal-length table restarts at sub-B001" || return 1
  libBIDSsh_table_iterator_reset row

  # Exit code 1 (normal EOF) vs 2 (errors) + stale row cleared on error.
  rc=0; libBIDSsh_table_iterator $'a\tb' row || rc=$?
  assert_equals "1" "$rc" "header-only table returns 1 (EOF)" || return 1
  rc=0; libBIDSsh_table_iterator $'\t\t' row || rc=$?
  assert_equals "1" "$rc" "all-tab header returns 1 (EOF)" || return 1

  row=([stale]="x")
  rc=0; libBIDSsh_table_iterator "$itbl" row "no_such_col" 2>/dev/null || rc=$?
  assert_equals "2" "$rc" "unknown sort column returns 2" || return 1
  assert_equals "0" "${#row[@]}" "unknown sort column clears stale row" || return 1

  row=([stale]="x")
  rc=0; libBIDSsh_table_iterator "$itbl" row --bogus 2>/dev/null || rc=$?
  assert_equals "2" "$rc" "unknown option returns 2" || return 1
  assert_equals "0" "${#row[@]}" "unknown option clears stale row" || return 1

  rc=0; libBIDSsh_table_iterator "$itbl" row --no-sort "run" 2>/dev/null || rc=$?
  assert_equals "2" "$rc" "--no-sort with sort column returns 2" || return 1
  rc=0; libBIDSsh_table_iterator "$itbl" 2>/dev/null || rc=$?
  assert_equals "2" "$rc" "missing arr_ref returns 2" || return 1

  # Sort failure propagates exit code 2 instead of silently returning 0 rows.
  local badsort="${test_tmpdir}/badsort"
  mkdir -p "$badsort"
  printf '#!/bin/sh\nexit 2\n' >"${badsort}/sort"
  chmod +x "${badsort}/sort"
  rc=0
  PATH="${badsort}:${PATH}" libBIDSsh_table_iterator "$itbl" row "run" 2>/dev/null || rc=$?
  assert_equals "2" "$rc" "failing sort propagates exit 2" || return 1

  assert_contains "Usage:" "$(libBIDSsh_table_iterator --help)" "table_iterator --help works" || return 1
  assert_contains "Usage: libBIDSsh_table_iterator_reset" "$(libBIDSsh_table_iterator_reset --help)" \
    "table_iterator_reset --help works" || return 1
  rc=0; libBIDSsh_table_iterator_reset 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "table_iterator_reset with 0 args returns 1" || return 1
  return 0
}

test_internal_helpers_direct() {
  local res rc
  _libBIDSsh_normalize_path "" res
  assert_equals "." "$res" "normalize empty -> ." || return 1
  _libBIDSsh_normalize_path "/" res
  assert_equals "/" "$res" "normalize / -> /" || return 1
  _libBIDSsh_normalize_path "///" res
  assert_equals "/" "$res" "normalize /// -> /" || return 1
  _libBIDSsh_normalize_path "./ds//sub-01/./anat/" res
  assert_equals "ds/sub-01/anat" "$res" "normalize collapses //, ./, trailing /" || return 1
  _libBIDSsh_normalize_path "/a/b/." res
  assert_equals "/a/b" "$res" "normalize strips trailing /." || return 1
  rc=0; _libBIDSsh_normalize_path "a" 2>/dev/null || rc=$?
  assert_equals "1" "$rc" "normalize wrong arg count returns 1" || return 1

  _libBIDSsh_relative_path "ds//sub-01/anat/x.nii" "./ds/" res
  assert_equals "sub-01/anat/x.nii" "$res" "relative_path equivalent spellings" || return 1
  _libBIDSsh_relative_path "/a/b.nii" "/" res
  assert_equals "a/b.nii" "$res" "relative_path below /" || return 1
  _libBIDSsh_relative_path "sub-01/x.nii" "." res
  assert_equals "sub-01/x.nii" "$res" "relative_path below ." || return 1
  rc=0; _libBIDSsh_relative_path "/other/x.nii" "/ds" res || rc=$?
  assert_equals "1" "$rc" "relative_path outside root returns 1" || return 1
  assert_equals "" "$res" "relative_path outside root sets empty" || return 1
  rc=0; _libBIDSsh_relative_path "ds/../ds/x.nii" "ds" res || rc=$?
  assert_equals "1" "$rc" "relative_path rejects .. component" || return 1

  # Direct _libBIDSsh_iterator_clear removes state keys.
  local tbl=$'a\n1\n2'
  declare -A ic_row=()
  libBIDSsh_table_iterator "$tbl" ic_row
  assert_equals "1" "${_LIBBIDSSH_ITER_POS[ic_row]:-}" "state present before clear" || return 1
  _libBIDSsh_iterator_clear "ic_row"
  assert_equals "NONE" "${_LIBBIDSSH_ITER_POS[ic_row]:-NONE}" "_libBIDSsh_iterator_clear removes POS" || return 1
  assert_equals "NONE" "${_LIBBIDSSH_ITER_ROWS[ic_row:0]:-NONE}" "_libBIDSsh_iterator_clear removes ROWS" || return 1
  return 0
}

echo "Starting libBIDS.sh test suite..."
echo "---"

run_test "Internal: _libBIDSsh_parse_filename" test_parse_filename
run_test "Internal: _libBIDSsh_parse_filename datatype/derivatives" test_parse_filename_datatype_derivatives
run_test "Internal: _libBIDSsh_parse_filename relative to root" test_parse_filename_relative_root
run_test "Internal: _libBIDSsh_parse_filename reserved keys and dots" test_parse_filename_reserved_keys_dots
run_test "Public API: libBIDSsh_parse_bids_to_table" test_parse_bids_to_table
run_test "Public API: libBIDSsh_parse_bids_to_table without jq" test_parse_bids_to_table_without_jq
run_test "Internal: _libBIDSsh_load_custom_entities" test_load_custom_entities
run_test "Public API: libBIDSsh_parse_bids_to_table .func.gii" test_parse_bids_to_table_func_gii
run_test "Public API: libBIDSsh_parse_bids_to_table keeps caller state" test_parse_bids_to_table_no_leaks
run_test "Public API: libBIDSsh_parse_bids_to_table follows symlinked dirs" test_parse_bids_to_table_symlinked_dirs
run_test "Public API: libBIDSsh_parse_bids_to_table directory recordings" test_parse_bids_to_table_directory_recordings
run_test "Public API: libBIDSsh_parse_bids_to_table core and table files" test_parse_bids_to_table_core_files
run_test "Public API: libBIDSsh_parse_bids_to_table discovery on bids-examples" test_parse_bids_to_table_discovery_bids_examples
run_test "Public API: libBIDSsh_parse_bids_to_table relative columns" test_parse_bids_to_table_relative_columns
run_test "Public API: libBIDSsh_parse_bids_to_table relative columns on bids-examples" test_parse_bids_to_table_relative_columns_bids_examples
run_test "Public API: libBIDSsh_table_filter" test_table_filter
run_test "Public API: libBIDSsh_table_filter patterns and --invert" test_table_filter_patterns
run_test "Public API: libBIDSsh_table_filter --invert complement (ds001)" test_table_filter_invert_complement
run_test "Public API: libBIDSsh_table_filter on ds001 data" test_table_filter_ds001
run_test "Public API: libBIDSsh_table_filter column errors" test_table_filter_columns
run_test "Public API: libBIDSsh_table_filter on POSIX awk" test_table_filter_posix_awk
run_test "Bash 4.3: empty arrays under set -u" test_empty_arrays_nounset
run_test "Public API: libBIDSsh_drop_na_columns" test_drop_na_columns
run_test "Public API: libBIDSsh_drop_na_columns short last row" test_drop_na_columns_short_last_row
run_test "Public API: libBIDSsh_drop_na_columns trailing newline" test_drop_na_columns_trailing_newline
run_test "Public API: libBIDSsh_drop_na_columns header only" test_drop_na_columns_header_only
run_test "Public API: libBIDSsh_drop_na_columns bids-examples" test_drop_na_columns_bids_examples
run_test "Public API: libBIDSsh_extension_json_rows_to_column_json_path" test_extension_json_rows_to_column_json_path
run_test "libBIDSsh_extension_json_rows_to_column_json_path ignores empty lines" test_extension_json_rows_to_column_json_path_trailing_newline
run_test "libBIDSsh_extension_json_rows_to_column_json_path is idempotent" test_extension_json_rows_to_column_json_path_idempotent
run_test "libBIDSsh_extension_json_rows_to_column_json_path bids-examples" test_extension_json_rows_to_column_json_path_bids_examples
run_test "Public API: libBIDSsh_table_column_to_array" test_table_column_to_array
run_test "Public API: libBIDSsh_table_column_to_array edge cases" test_table_column_to_array_edge_cases
run_test "Public API: libBIDSsh_table_column_to_array bids-examples" test_table_column_to_array_bids_examples
run_test "Public API: libBIDSsh_table_iterator" test_table_iterator
run_test "Public API: libBIDSsh_table_iterator direct call" test_table_iterator_direct_call
run_test "Public API: libBIDSsh_table_iterator state" test_table_iterator_state
run_test "Public API: libBIDSsh_table_iterator empty fields" test_table_iterator_empty_fields
run_test "Public API: libBIDSsh_table_iterator no globals" test_table_iterator_no_globals
run_test "Public API: libBIDSsh_table_iterator array names" test_table_iterator_array_names
run_test "Public API: libBIDSsh_table_iterator on bids-examples" test_table_iterator_bids_examples
run_test "Public API: libBIDSsh_json_to_associative_array" test_json_to_associative_array
run_test "Public API: libBIDSsh_json_to_associative_array round-trip" test_json_to_associative_array_roundtrip
run_test "Public API: libBIDSsh_json_to_associative_array errors" test_json_to_associative_array_errors
run_test "Public API: libBIDSsh_json_to_associative_array on bids-examples" test_json_to_associative_array_bids_examples
run_test "Internal: _libBIDSsh_path_is_ignored (.bidsignore matcher)" test_bidsignore_matcher
run_test "Internal: default ignores match bids-validator" test_bidsignore_defaults_match_validator
run_test "Public API: libBIDSsh_parse_bids_to_table .bidsignore" test_bidsignore_parser
run_test "Public API: libBIDSsh_parse_bids_to_table root-anchored defaults" test_bidsignore_parser_root_anchored_defaults
run_test "Public API: libBIDSsh_parse_bids_to_table .bidsignore root spelling" test_bidsignore_parser_root_spelling
run_test "Public API: libBIDSsh_apply_bidsignore" test_apply_bidsignore
run_test "Public API: libBIDSsh_apply_bidsignore empty fields" test_apply_bidsignore_empty_fields
run_test "Public API: libBIDSsh_apply_bidsignore root spelling" test_apply_bidsignore_root_spelling
run_test "Main block: direct execution" test_main_entrypoint
run_test "Hygiene: sourcing safety, shopt, re-sourcing, and version guard" test_sourcing_safety_and_shopt_hygiene
run_test "Hygiene: caller IFS safety" test_caller_ifs_safety
run_test "Security: nameref validation, type checks, and collisions" test_nameref_security_and_collisions
run_test "Public API: libBIDSsh_parse_filename edge cases" test_parse_filename_edge_cases
run_test "Public API: custom entities overrides and validation" test_custom_entities_overrides_and_validation
run_test "BIDS coverage: raw schema additions and derivatives" test_bids_raw_and_derivative_coverage
run_test "Public API: JSON exact-stem join and BIDS inheritance" test_json_sidecar_exact_and_inheritance
run_test "Public API: JSON 0-byte, multi-doc, and error paths" test_json_empty_and_multidoc_errors
run_test "Public API: .bidsignore compiler edge cases and symlinks" test_bidsignore_edge_cases_and_symlinks
run_test "Public API: uniform aliases, stdin/pipelines, and strict errors" test_uniform_api_and_pipelines
run_test "Internal: normalize_path, relative_path, and iterator_clear" test_internal_helpers_direct

echo "---"
echo "Test summary:"
echo "Executed: $tests_run"
echo "Passed:   $tests_passed"
echo "Failed:   $tests_failed"
echo "Skipped:  $tests_skipped"

if ((tests_failed > 0)); then
  exit 1
fi
