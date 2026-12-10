#!/usr/bin/env bash

# Regenerate every schema-derived block used by libBIDS.sh from schema.json,
# plus cleanly separated BIDS-Derivatives additions used by libBIDS.sh.
#
# Usage: ./generate_entity_patterns.sh [path/to/schema.json]
#
# schema.json is the authoritative BIDS specification source. Download it from:
#   https://bids-specification.readthedocs.io/en/latest/schema.json
#
# BIDS nomenclature (see schema objects.entities):
#   entity key  = schema .name        (e.g. "sub")  -> filename token
#   entity name = schema object key   (e.g. "subject") -> table column header
# rules.entities provides the canonical filename ordering of entities.
#
# The parser matches files by suffix and extension only. The entity lists are
# used for table columns and custom-entity collision checks.

set -euo pipefail

if (($# > 1)); then
  echo "Usage: $0 [path/to/schema.json]" >&2
  exit 1
fi

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  echo "Usage: $0 [path/to/schema.json]"
  exit 0
fi

schema_file="${1:-schema.json}"

if [[ ! -f "${schema_file}" ]]; then
  echo "Error: Schema file '${schema_file}' not found" >&2
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "Error: jq is required to read '${schema_file}'" >&2
  exit 1
fi

# Cleanly separated BIDS-Derivatives additions not yet in core schema objects
# (used by fMRIPrep / common BIDS-Derivatives datasets in bids-examples).
deriv_entity_keys=(from to mode)
deriv_entity_names=(from to mode)
deriv_suffixes=(AROMAnoiseICs boldref inflated midthickness mixing pial smoothwm sphere timeseries white xfm)
deriv_extensions=(.csv .h5 .surf.gii)

# Single-pass jq extraction of all schema-derived lists.
schema_entity_keys_line=$(jq -r '[.rules.entities[] as $e | .objects.entities[$e].name] | join(" ")' "${schema_file}")
schema_entity_names_line=$(jq -r '.rules.entities | join(" ")' "${schema_file}")
schema_suffixes_pipe=$(jq -r '[.objects.suffixes[].value] | join("|")' "${schema_file}")
schema_extensions_pipe=$(jq -r '
  [.objects.extensions[].value
   | select(. != ".*" and . != "/" and . != "")
   | sub("/$"; "")]
  | unique
  | join("|")
' "${schema_file}")
schema_ext_regex_pipe=$(jq -r '
  [.objects.extensions[].value
   | select(. != ".*" and . != "/" and . != "")
   | sub("/$"; "")
   | sub("^\\."; "")
   | gsub("\\."; "\\.")]
  | unique
  | join("|")
' "${schema_file}")
schema_dir_extensions=$(jq -r '
  [.objects.extensions[].value
   | select(. != "/" and endswith("/"))
   | sub("/$"; "")]
  | unique
  | join(" ")
' "${schema_file}")
schema_table_stems=$(jq -r '
  [.rules.files.common.tables[] | select(.stem != null) | .stem]
  | join(" ")
' "${schema_file}")
schema_core_json_files=$(jq -r '
  [.rules.files.common.core[] | select(.path != null and (.path | endswith(".json"))) | .path]
  | join(" ")
' "${schema_file}")
schema_datatypes_pipe=$(jq -r '[.objects.datatypes | keys[]] | join("|")' "${schema_file}")
schema_opaque_dirs=$(jq -r '
  [.rules.directories.raw | to_entries[] | select(.value.opaque == true and .key != "derivatives") | .value.name]
  | sort
  | join(" ")
' "${schema_file}")

# Combine raw schema lists with derivative additions cleanly (no duplicates).
all_suffixes_pipe=$(jq -rn \
  --arg raw "${schema_suffixes_pipe}" \
  --arg deriv "$(
    IFS='|'
    echo "${deriv_suffixes[*]}"
  )" \
  '($raw | split("|")) + ($deriv | split("|")) | unique | join("|")')

all_extensions_pipe=$(jq -rn \
  --arg raw "${schema_extensions_pipe}" \
  --arg deriv "$(
    IFS='|'
    echo "${deriv_extensions[*]}"
  )" \
  '($raw | split("|")) + ($deriv | split("|")) | unique | join("|")')

all_ext_regex_pipe=$(jq -rn \
  --arg raw "${schema_ext_regex_pipe}" \
  --arg deriv "$(
    IFS='|'
    echo "${deriv_extensions[*]}"
  )" \
  '($raw | split("|")) + ($deriv | split("|") | map(sub("^\\."; "") | gsub("\\."; "\\."))) | unique | join("|")')

all_entity_keys_line="${schema_entity_keys_line} ${deriv_entity_keys[*]}"
all_entity_names_line="${schema_entity_names_line} ${deriv_entity_names[*]}"
all_entity_names_tab="${all_entity_names_line// /\\t}"

echo "=== RAW BIDS SCHEMA ($(jq -r '"\(.bids_version // "unknown") / schema \(.schema_version // "unknown")"' "${schema_file}")) ==="
echo

echo "### schema entity keys (canonical rules.entities order) ###"
printf '%s\n' "${schema_entity_keys_line}"

echo
echo "### schema entity names (canonical rules.entities order) ###"
printf '%s\n' "${schema_entity_names_line}"

echo
echo "### schema suffixes alternation ###"
printf '_@(%s)\n' "${schema_suffixes_pipe}"

echo
echo "### schema extensions alternation (drops '.*', '/', ''; strips trailing '/') ###"
printf '@(%s)\n' "${schema_extensions_pipe}"

echo
echo "### schema ext_regex (escaped, for _libBIDSsh_parse_filename) ###"
printf '\\.(%s)$\n' "${schema_ext_regex_pipe}"

echo
echo "### directory-type extensions (find prunes these; the directory is one row) ###"
printf '%s\n' "${schema_dir_extensions}"

echo
echo "### table stems (rules.files.common.tables with a stem; '*' is phenotype/<name>) ###"
printf '%s\n' "${schema_table_stems}"

echo
echo "### core root JSON files (rules.files.common.core) ###"
printf '%s\n' "${schema_core_json_files}"

echo
echo "### opaque raw directories (rules.directories.raw, excluding derivatives) ###"
printf '%s\n' "${schema_opaque_dirs}"

echo
echo "### datatype regex (anchored to a whole path component; for libBIDSsh_parse_filename) ###"
printf '(^|/)(%s)$\n' "${schema_datatypes_pipe}"

echo
echo "=== COMBINED BLOCKS FOR libBIDS.sh (RAW SCHEMA + BIDS-DERIVATIVES ADDITIONS) ==="
echo

echo "### _LIBBIDSSH_STANDARD_ENTITY_KEYS (Bash array literal) ###"
printf '(%s)\n' "${all_entity_keys_line}"

echo
echo "### _LIBBIDSSH_STANDARD_ENTITY_NAMES (Bash array literal) ###"
printf '(%s)\n' "${all_entity_names_line}"

echo
echo "### entities_name_order (tab-separated) ###"
printf '%s\n' "${all_entity_names_tab}"

echo
echo "### used_keys (standard + derivative + reserved internal keys) ###"
printf '%s derivatives datatype suffix extension path _key_order\n' "${all_entity_keys_line}"

echo
echo "### used_names (fixed + standard + derivative + trailing columns) ###"
printf 'derivatives datatype %s suffix extension path json_path\n' "${all_entity_names_line}"

echo
echo "### combined suffixes alternation ###"
printf '_@(%s)\n' "${all_suffixes_pipe}"

echo
echo "### combined extensions alternation ###"
printf '@(%s)\n' "${all_extensions_pipe}"

echo
echo "### combined ext_regex (for libBIDSsh_parse_filename) ###"
printf '\\.(%s)$\n' "${all_ext_regex_pipe}"
