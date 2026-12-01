#!/usr/bin/env bash
# lib/bundle.sh - ZIP bundle creation and extraction logic

# Source dependencies
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/tools.sh
source "${SCRIPT_DIR}/tools.sh"
# shellcheck source=lib/security.sh
source "${SCRIPT_DIR}/security.sh"

# ============================================================================
# Bundle Naming Constants
# ============================================================================

# Bundle filename prefix - single source of truth for bundle name pattern
# Used by: bundle.sh, utils.sh, backend_local.sh, backend_gokapi.sh
# Guard prevents re-declaration errors when sourced multiple times
if [[ -z "${BUNDLE_NAME_PREFIX:-}" ]]; then
    readonly BUNDLE_NAME_PREFIX="CodingAgentConfig"
fi

# Generate bundle filename following naming convention:
# Issue #41: New format: ${BUNDLE_NAME_PREFIX}_<HOST>_<USER>_<TOOL>_<YYMMDD-HHMMSS>.zip
# Note: Hostnames, usernames, and tool names must not contain underscores,
#       as underscores are used as field delimiters in the bundle naming convention.
# Usage: bundle_generate_filename [user] [tool]
# Returns: 0 on success, 1 if hostname, username, or tool contains underscores
bundle_generate_filename() {
    local host user tool timestamp

    host=$(hostname -s)
    user="${1:-$USER}"
    tool="${2:-all}"

    # Validate hostname doesn't contain underscores (field delimiter)
    if [[ "$host" == *_* ]]; then
        utils_error "Hostname '$host' contains underscores, which conflicts with bundle naming convention"
        return 1
    fi

    # Validate username doesn't contain underscores (field delimiter)
    if [[ "$user" == *_* ]]; then
        utils_error "Username '$user' contains underscores, which conflicts with bundle naming convention"
        return 1
    fi

    # Validate tool name doesn't contain underscores (field delimiter)
    if [[ "$tool" == *_* ]]; then
        utils_error "Tool name '$tool' contains underscores, which conflicts with bundle naming convention"
        return 1
    fi

    timestamp=$(date +%y%m%d-%H%M%S)

    echo "${BUNDLE_NAME_PREFIX}_${host}_${user}_${tool}_${timestamp}.zip"
}

# Parse bundle filename to extract metadata
# Supports both old and new formats for backward compatibility:
#   Old (4-segment): ${BUNDLE_NAME_PREFIX}_HOST_USER_YYMMDD-HHMMSS  -> tool defaults to "all"
#   New (5-segment): ${BUNDLE_NAME_PREFIX}_HOST_USER_TOOL_YYMMDD-HHMMSS
# Returns: host user tool timestamp (space-separated)
# Note: Hostnames, usernames, and tool names must not contain underscores, as the
#       bundle naming convention uses underscores as field delimiters.
bundle_parse_filename() {
    local filename="$1"
    local bn

    # Strip path and .zip extension
    bn=$(basename "$filename" .zip)

    # Try new 5-segment format first: PREFIX_HOST_USER_TOOL_YYMMDD-HHMMSS
    if [[ "$bn" =~ ^${BUNDLE_NAME_PREFIX}_([^_]+)_([^_]+)_([^_]+)_([0-9]{6}-[0-9]{6})$ ]]; then
        echo "${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[3]} ${BASH_REMATCH[4]}"
        return 0
    fi

    # Fall back to old 4-segment format: PREFIX_HOST_USER_YYMMDD-HHMMSS (tool="all")
    if [[ "$bn" =~ ^${BUNDLE_NAME_PREFIX}_([^_]+)_([^_]+)_([0-9]{6}-[0-9]{6})$ ]]; then
        echo "${BASH_REMATCH[1]} ${BASH_REMATCH[2]} all ${BASH_REMATCH[3]}"
        return 0
    fi

    return 1
}

# Get specific field from bundle filename by field number
# Usage: _bundle_get_field <filename> <field_num>
# Fields: 1=host, 2=user, 3=tool, 4=timestamp
_bundle_get_field() {
    local filename="$1"
    local field_num="$2"
    local parsed
    if parsed=$(bundle_parse_filename "$filename"); then
        echo "$parsed" | cut -d' ' -f"$field_num"
    fi
}

bundle_get_host() { _bundle_get_field "$1" 1; }
bundle_get_user() { _bundle_get_field "$1" 2; }
bundle_get_tool() { _bundle_get_field "$1" 3; }
bundle_get_timestamp() { _bundle_get_field "$1" 4; }

# Create a bundle ZIP from user's configuration files
# Usage: bundle_create <home_dir> <output_file> [tool]
# Returns: 0 on success, 1 on failure
bundle_create() {
    local home_dir="$1"
    local output_file="$2"
    local tool="${3:-all}"

    # Validate home directory exists
    if [[ ! -d "$home_dir" ]]; then
        utils_error "Home directory not found: $home_dir"
        return 1
    fi

    utils_verbose "Creating bundle from: $home_dir"
    utils_verbose "Tool filter: $tool"

    # Collect files that exist
    local files=()
    local rel_path

    while IFS= read -r rel_path; do
        [[ -z "$rel_path" ]] && continue

        local abs_path="${home_dir}/${rel_path}"
        if [[ -f "$abs_path" ]]; then
            files+=("$rel_path")
            utils_verbose "Including file: $rel_path"
        fi
    done < <(tools_get_files "$tool" "--include-settings")

    if [[ ${#files[@]} -eq 0 ]]; then
        utils_error "No configuration files found to bundle"
        return 1
    fi

    # Create ZIP from home directory
    local output_dir
    output_dir=$(dirname "$output_file")
    if ! mkdir -p "$output_dir"; then
        utils_error "Failed to create output directory: $output_dir"
        return 1
    fi

    # Change to home dir and create ZIP with relative paths
    local zip_output
    if ! zip_output=$(cd "$home_dir" && zip -q "$output_file" "${files[@]}" 2>&1); then
        utils_error "Failed to create bundle: zip command failed"
        [[ -n "$zip_output" ]] && utils_error "$zip_output"
        return 1
    fi

    if [[ ! -f "$output_file" ]]; then
        utils_error "Failed to create bundle: output file not created"
        return 1
    fi

    echo "Created bundle: $output_file (${#files[@]} files)"
    return 0
}

# Backup an existing file before overwriting
# Usage: _bundle_backup_file <dst_file> <entry> <timestamp>
# Internal helper for bundle_extract
_bundle_backup_file() {
    local dst_file="$1"
    local entry="$2"
    local timestamp="$3"

    if [[ -f "$dst_file" ]]; then
        local backup="${dst_file}.backup${timestamp}"
        if cp -a "$dst_file" "$backup"; then
            echo "  backup: ${entry} -> ${entry}.backup${timestamp}"
        else
            utils_warn "Failed to backup $entry - continuing without backup"
        fi
    fi
}

# Install a file from temp directory to destination with proper permissions
# Usage: _bundle_install_file <src_file> <dst_file> <username> <entry>
# Returns: 0 on success, 1 on failure
# Internal helper for bundle_extract
_bundle_install_file() {
    local src_file="$1"
    local dst_file="$2"
    local username="$3"
    local entry="$4"

    if ! mv "$src_file" "$dst_file"; then
        utils_error "Failed to install file: $entry"
        return 1
    fi
    security_secure_file "$dst_file" "$username"
    echo "  extracted: $entry"
    return 0
}

# Ensure destination directory exists with secure permissions
# Usage: _bundle_ensure_dir <dst_dir> <username>
# Returns: 0 on success, 1 on failure
# Internal helper for bundle_extract
_bundle_ensure_dir() {
    local dst_dir="$1"
    local username="$2"

    if [[ ! -d "$dst_dir" ]]; then
        if ! mkdir -p "$dst_dir"; then
            utils_error "Failed to create directory: $dst_dir"
            return 1
        fi
        security_secure_dir "$dst_dir" "$username"
    fi
    return 0
}

# Format an epoch (seconds) as local "YYYY-MM-DD HH:MM" (GNU and BSD date)
_bundle_fmt_epoch() {
    date -d "@$1" '+%Y-%m-%d %H:%M' 2>/dev/null || date -r "$1" '+%Y-%m-%d %H:%M' 2>/dev/null || echo "$1"
}

# Issue #141: decide whether a bundled Claude session should replace the local
# one. Prints the reason and returns 1 to skip the entry, 0 to install it.
# Usage: _bundle_claude_session_gate <bundled-file> <local-file> <bundle_host>
_bundle_claude_session_gate() {
    local src="$1" dst="$2" bundle_host="$3"
    local bstate lstate
    bstate=$(tools_claude_session_state "$src")

    case "$bstate" in
        empty)
            echo "  skipped (no Claude session in bundle; ${bundle_host} was logged out when it pushed): .claude/.credentials.json"
            return 1
            ;;
        expired\ *)
            local when
            when=$(_bundle_fmt_epoch "${bstate#expired }")
            lstate=$(tools_claude_session_state "$dst")
            if [[ "$lstate" == valid\ * ]]; then
                echo "  skipped (stale): .claude/.credentials.json (bundle's Claude access token expired ${when}; keeping the working local login)"
                return 1
            fi
            utils_warn "Claude session in this bundle is stale: its access token expired ${when}. If ${bundle_host} has used Claude since, the refresh token is already used up and Claude will say 'Login expired'. Fix: run 'cac push' on ${bundle_host}, then 'cac pull' here."
            return 0
            ;;
    esac
    return 0
}

# Issue #136: ~/.claude.json is mostly host-local state (mcpServers, projects,
# machineID, userID, caches); only the login identity `oauthAccount` belongs to
# the account. For a bundle from another host or user, take `oauthAccount` from
# the bundle and keep every other key of the local file. The local file is
# never replaced wholesale: without jq, or when either file is not a JSON
# object, it stays untouched and the reason is printed.
# Usage: _bundle_merge_claude_json <bundled-file> <local-file> <username> <timestamp> <bundle_host>
# Returns: 0 (a skipped merge is not an extract failure)
_bundle_merge_claude_json() {
    local src="$1" dst="$2" username="$3" timestamp="$4" bundle_host="$5"
    local entry=".claude.json"

    if ! command -v jq >/dev/null 2>&1; then
        echo "  skipped (jq not installed, cannot merge the file from ${bundle_host}; local file kept): ${entry}"
        return 0
    fi
    if ! jq -e 'type == "object"' "$dst" >/dev/null 2>&1; then
        echo "  skipped (local file is not valid JSON; kept as is): ${entry}"
        return 0
    fi
    if ! jq -e 'type == "object"' "$src" >/dev/null 2>&1; then
        echo "  skipped (bundled file is not valid JSON; local file kept): ${entry}"
        return 0
    fi
    if ! jq -e 'has("oauthAccount")' "$src" >/dev/null 2>&1; then
        echo "  skipped (bundle from ${bundle_host} has no login in it; local file kept): ${entry}"
        return 0
    fi

    local tmp
    if ! tmp=$(mktemp "${dst}.cac-merge.XXXXXX"); then
        utils_warn "Merge of ${entry} skipped (mktemp failed); local file kept"
        return 0
    fi
    if ! jq --slurpfile bundled "$src" '.oauthAccount = $bundled[0].oauthAccount' "$dst" > "$tmp" 2>/dev/null; then
        rm -f "$tmp"
        utils_warn "Merge of ${entry} failed; local file kept"
        return 0
    fi

    _bundle_backup_file "$dst" "$entry" "$timestamp"
    if ! mv "$tmp" "$dst"; then
        rm -f "$tmp"
        utils_warn "Merge of ${entry} could not be written; local file kept"
        return 0
    fi
    security_secure_file "$dst" "$username"
    echo "  merged (login from ${bundle_host}; local MCP servers, projects and IDs kept): ${entry}"
    return 0
}

# Issue #167: the live settings file (~/.claude/settings.json) carries hooks,
# env, statusLine and plugins added after the bundle was pushed; replacing it
# silently switches off guards. The live file is the base: the bundle only adds
# top-level keys the live file lacks, and inside a top-level object (env,
# enabledPlugins, extraKnownMarketplaces, permissions …) only the entries it
# lacks, each taken whole: one setting is never assembled from two files, and
# statusLine is always taken whole. `hooks` become a per-event union: a bundled
# entry adds only the hooks not yet present under the same matcher (same
# command, or the same hook object when it has no command). Nothing local is
# ever removed. Without jq, when either file is not a JSON object, or when a
# hooks section has an unexpected shape, the live file stays untouched and the
# reason is printed.
# Usage: _bundle_merge_settings_json <bundled-file> <local-file> <username> <timestamp> <entry>
# Returns: 0 (a skipped merge is not an extract failure)
_bundle_merge_settings_json() {
    local src="$1" dst="$2" username="$3" timestamp="$4" entry="$5"

    if ! command -v jq >/dev/null 2>&1; then
        echo "  skipped (jq not installed, cannot merge; live file kept): ${entry}"
        return 0
    fi
    if ! jq -e 'type == "object"' "$dst" >/dev/null 2>&1; then
        echo "  skipped (live file is not valid JSON; kept as is): ${entry}"
        return 0
    fi
    if ! jq -e 'type == "object"' "$src" >/dev/null 2>&1; then
        echo "  skipped (bundled file is not valid JSON; live file kept): ${entry}"
        return 0
    fi
    local hooks_shape='(.hooks // {}) | type == "object" and all(.[];
        type == "array" and all(.[]; type == "object" and (.hooks | type) == "array"
            and all(.hooks[]; type == "object")))'
    if ! jq -e "$hooks_shape" "$dst" >/dev/null 2>&1 || ! jq -e "$hooks_shape" "$src" >/dev/null 2>&1; then
        echo "  skipped (hooks section has an unexpected shape; live file kept): ${entry}"
        return 0
    fi

    local tmp
    if ! tmp=$(mktemp "${dst}.cac-merge.XXXXXX"); then
        utils_warn "Merge of ${entry} skipped (mktemp failed); live file kept"
        return 0
    fi
    # shellcheck disable=SC2016  # jq program, not shell expansion
    if ! jq --slurpfile bundled "$src" '
        def add_missing($b): reduce ($b | keys_unsorted[]) as $k (.; if has($k) then . else .[$k] = $b[$k] end);
        def fill($b):
            reduce ($b | keys_unsorted[]) as $k (.;
                if has($k) | not then .[$k] = $b[$k]
                elif $k != "statusLine" and (.[$k] | type) == "object" and ($b[$k] | type) == "object"
                then .[$k] |= add_missing($b[$k])
                else . end);
        def same_matcher_hooks($list; $m):
            [$list[] | select((.matcher // "") == $m) | .hooks[]];
        def add_entry($e):
            . as $list
            | same_matcher_hooks($list; $e.matcher // "") as $present
            | ($present | map(.command | select(. != null))) as $present_commands
            | ($e | .hooks |= map(select(
                  if .command != null then (.command as $c | $present_commands | index([$c]) | not)
                  else (. as $h | $present | index([$h]) | not) end))) as $missing
            | if ($missing.hooks | length) == 0 then $list else $list + [$missing] end;
        $bundled[0] as $b
        | (if has("hooks") or ($b | has("hooks")) then
              reduce (($b.hooks // {}) | keys_unsorted[]) as $ev ((.hooks // {});
                  .[$ev] = reduce ($b.hooks[$ev] // [])[] as $e ((.[$ev] // []); add_entry($e)))
           else null end) as $hooks
        | fill($b | del(.hooks))
        | if $hooks == null then . else .hooks = $hooks end
    ' "$dst" > "$tmp" 2>/dev/null; then
        rm -f "$tmp"
        utils_warn "Merge of ${entry} failed; live file kept"
        return 0
    fi

    if cmp -s "$tmp" <(jq . "$dst"); then
        rm -f "$tmp"
        echo "  merged (nothing new in bundle; nothing local removed): ${entry}"
        return 0
    fi

    local added_keys added_hooks
    # shellcheck disable=SC2016  # jq program, not shell expansion
    added_keys=$(jq -rn --slurpfile l "$dst" --slurpfile m "$tmp" '
        [$m[0] | paths(scalars) | map(tostring) | join(".")] - [$l[0] | paths(scalars) | map(tostring) | join(".")]
        | map(select(startswith("hooks.") | not) | split(".")[0]) | unique | join(", ")')
    # shellcheck disable=SC2016  # jq program, not shell expansion
    added_hooks=$(jq -rn --slurpfile l "$dst" --slurpfile m "$tmp" '
        def hook_count($s): [$s.hooks // {} | .[][]?.hooks[]?] | length;
        hook_count($m[0]) - hook_count($l[0])')

    _bundle_backup_file "$dst" "$entry" "$timestamp"
    if ! mv "$tmp" "$dst"; then
        rm -f "$tmp"
        utils_warn "Merge of ${entry} could not be written; live file kept"
        return 0
    fi
    security_secure_file "$dst" "$username"
    echo "  merged (live file kept as base; added from bundle: ${added_keys:-no keys}, ${added_hooks} hook(s); nothing local removed): ${entry}"
    return 0
}

# Rewrite baked-in source-user home paths in an extracted file to the target home.
# Issue #81: .claude.json embeds absolute /home/<sourceuser> paths (hook commands,
# MCP server binaries, per-project keys). On a cross-user pull these must point at
# the target user's home or hooks/MCP break and the session reads as not-logged-in.
# The rewrite is boundary-anchored (source home must be followed by '/' or '"'),
# so a longer prefix like /home/robert is never corrupted. No-op when the source
# and destination homes are identical (own-host / own-user pull).
# Usage: _bundle_rewrite_home_paths <file> <src_home> <dst_home> <username>
_bundle_rewrite_home_paths() {
    local file="$1"
    local src_home="$2"
    local dst_home="$3"
    local username="$4"

    [[ "$src_home" == "$dst_home" ]] && return 0
    [[ -f "$file" ]] || return 0

    # Escape for a sed s-command delimited by '#' (paths never contain '#'):
    #   pattern: escape BRE metacharacters in the source home
    #   replacement: escape '\' and '&'
    local src_esc dst_esc
    src_esc=$(printf '%s' "$src_home" | sed -e 's/[][\.*^$/]/\\&/g')
    dst_esc=$(printf '%s' "$dst_home" | sed -e 's/[\&]/\\&/g')

    local tmp
    if ! tmp=$(mktemp); then
        utils_warn "Path rewrite skipped (mktemp failed): $file"
        return 0
    fi

    # Match <src_home> only when followed by '/' (subpath) or '"' (JSON string end),
    # capturing that boundary char and preserving it in the replacement.
    if sed "s#${src_esc}\\([/\"]\\)#${dst_esc}\\1#g" "$file" > "$tmp" 2>/dev/null && mv "$tmp" "$file"; then
        security_secure_file "$file" "$username"
        echo "  rewrote home paths (${src_home} -> ${dst_home}): $(basename "$file")"
    else
        rm -f "$tmp"
        utils_warn "Path rewrite failed for $file — leaving extracted content unchanged"
    fi
    return 0
}

# Extract ZIP to temp directory
# Usage: _bundle_extract_to_temp <zip_file> <temp_dir>
# Returns: 0 on success, 1 on failure
_bundle_extract_to_temp() {
    local zip_file="$1"
    local temp_dir="$2"

    if ! unzip -q -o "$zip_file" -d "$temp_dir"; then
        utils_error "Failed to extract ZIP: $zip_file"
        return 1
    fi
    return 0
}

# Extract a bundle ZIP to user's home directory
# Usage: bundle_extract <zip_file> <home_dir> <username> [tool_filter]
# Settings files (from _SETTINGS_REGISTRY) are only extracted when the bundle's
# hostname+user match the current host+target user. This prevents host-specific
# config (e.g. teammateMode) from being overwritten by bundles from other hosts.
# When <tool_filter> is given (Issue #76 legacy _all_ read-fallback), only that
# tool's files are installed — the rest of the archive is skipped, so a legacy
# combined bundle can supply just the tools that have no per-tool bundle.
bundle_extract() {
    local zip_file="$1"
    local home_dir="$2"
    local username="$3"
    local tool_filter="${4:-}"

    utils_verbose "Extracting bundle: $zip_file"
    utils_verbose "Target directory: $home_dir"
    utils_verbose "Target user: $username"

    # Validate ZIP security
    if ! security_validate_zip "$zip_file" "$home_dir"; then
        return 1
    fi

    # Determine if settings files should be extracted
    # Only when bundle host+user matches current host+target user
    local bundle_host bundle_user current_host
    bundle_host=$(bundle_get_host "$zip_file")
    bundle_user=$(bundle_get_user "$zip_file")
    current_host=$(hostname -s)

    # same_origin: the bundle was pushed by this user on this host. Settings
    # files are only extracted then; .claude.json is merged otherwise (#136).
    local same_origin="false"
    if [[ "$bundle_host" == "$current_host" && "$bundle_user" == "$username" ]]; then
        same_origin="true"
        utils_verbose "Host+user match — settings files will be extracted"
    else
        utils_verbose "Host+user mismatch (bundle=${bundle_host}/${bundle_user}, current=${current_host}/${username}) — skipping settings files"
    fi

    # Build list of settings file paths for skip check
    local -A settings_files_map
    local sf
    while IFS= read -r sf; do
        [[ -z "$sf" ]] && continue
        settings_files_map["$sf"]=1
    done < <(tools_get_settings_files "all")

    # When a tool filter is set, build the allowed-file set for that tool.
    # Any archive entry not in the set is skipped (Issue #76 legacy fallback).
    local -A allowed_files_map
    local use_tool_filter="false"
    if [[ -n "$tool_filter" ]]; then
        use_tool_filter="true"
        local af
        while IFS= read -r af; do
            [[ -z "$af" ]] && continue
            allowed_files_map["$af"]=1
        done < <(tools_get_files "$tool_filter" "--include-settings")
    fi

    # Issue #81: derive source/target homes so .claude.json's baked-in
    # /home/<sourceuser> paths can be rewritten to the target user's home.
    local src_home dst_home
    if [[ "$bundle_user" == "root" ]]; then
        src_home="/root"
    else
        src_home="/home/${bundle_user}"
    fi
    dst_home="$home_dir"

    # Create secure temp directory for extraction
    # NOTE: Uses explicit cleanup instead of RETURN trap to avoid overwriting
    # caller's RETURN trap (e.g., utils_download_and_extract).
    local temp_dir
    security_init_temp_dir temp_dir "cac-extract"

    # Extract to temp directory first
    if ! _bundle_extract_to_temp "$zip_file" "$temp_dir"; then
        rm -rf "$temp_dir"
        return 1
    fi

    # Process each file in the archive
    local timestamp
    timestamp=$(date +%y%m%d-%H%M%S)

    local entry
    local extract_failed="false"
    while IFS= read -r entry; do
        [[ -z "$entry" ]] && continue
        [[ "$entry" == */ ]] && continue  # Skip directories

        # Skip settings files when host+user don't match
        if [[ "$same_origin" == "false" && -n "${settings_files_map[$entry]+isset}" ]]; then
            echo "  skipped (host-specific): $entry"
            continue
        fi

        # Skip entries outside the requested tool's file set (tool-filtered extract)
        if [[ "$use_tool_filter" == "true" && -z "${allowed_files_map[$entry]+isset}" ]]; then
            continue
        fi

        local src_file="${temp_dir}/${entry}"
        local dst_file="${home_dir}/${entry}"

        # Issue #141: never install an empty or stale Claude session over a
        # working local login, and never apply a stale one silently.
        if [[ "$entry" == ".claude/.credentials.json" ]] \
            && ! _bundle_claude_session_gate "$src_file" "$dst_file" "$bundle_host"; then
            continue
        fi

        # Issue #136: a foreign bundle (host or user differs) only brings the
        # login identity into an existing local .claude.json.
        if [[ "$entry" == ".claude.json" && "$same_origin" == "false" && -f "$dst_file" ]]; then
            _bundle_merge_claude_json "$src_file" "$dst_file" "$username" "$timestamp" "$bundle_host"
            continue
        fi

        # Issue #167: a live settings file is merged into, never replaced.
        if [[ -n "${settings_files_map[$entry]+isset}" && -f "$dst_file" ]]; then
            if [[ "$entry" == *.json ]]; then
                _bundle_merge_settings_json "$src_file" "$dst_file" "$username" "$timestamp" "$entry"
            else
                echo "  skipped (no merge rule for this settings file type; live file kept): $entry"
            fi
            continue
        fi

        if ! _bundle_ensure_dir "$(dirname "$dst_file")" "$username"; then
            extract_failed="true"
            break
        fi
        _bundle_backup_file "$dst_file" "$entry" "$timestamp"
        if ! _bundle_install_file "$src_file" "$dst_file" "$username" "$entry"; then
            extract_failed="true"
            break
        fi

        # Issue #81: repoint source-user home paths inside .claude.json
        if [[ "$entry" == ".claude.json" ]]; then
            _bundle_rewrite_home_paths "$dst_file" "$src_home" "$dst_home" "$username"
        fi

    done < <(security_list_zip_entries "$zip_file")

    rm -rf "$temp_dir"
    [[ "$extract_failed" == "true" ]] && return 1
    return 0
}

# List contents of a bundle without extracting
bundle_list_contents() {
    local zip_file="$1"

    if [[ ! -f "$zip_file" ]]; then
        utils_error "Bundle not found: $zip_file"
        return 1
    fi

    unzip -l "$zip_file"
}
