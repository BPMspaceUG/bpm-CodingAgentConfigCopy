# cac - Coding Agent Config

A production-grade CLI tool for managing versioned ZIP-based configuration bundles for AI coding assistants. Supports centralized storage with Gokapi backend or local filesystem.

## Supported Tools

- **Claude Code** (Anthropic)
- **Codex CLI** (OpenAI)
- **Gemini CLI** (Google)
- **Mistral Vibe** (<a href="https://mistral.ai" target="_blank">Mistral AI</a>)
- **OpenCode** (<a href="https://opencode.ai" target="_blank">provider-agnostic</a>) — `check` / `push` / `pull` only; `env install` pending ([#80](https://github.com/BPMspaceUG/bpm-CodingAgentConfigCopy/issues/80))

## Installation

### Quick Install (curl|bash)

#### User-local Install (no root required)

```bash
curl -fsSL https://raw.githubusercontent.com/BPMspaceUG/bpm-CodingAgentConfigCopy/main/install.sh | bash
```

#### System-wide Install (requires root)

```bash
curl -fsSL https://raw.githubusercontent.com/BPMspaceUG/bpm-CodingAgentConfigCopy/main/install.sh | sudo bash
```

### Installation Location Flags

Control where cac is installed with explicit flags:

| Flag | Behavior |
|------|----------|
| `--user` | Install to `~/.local/bin` only (works even as root) |
| `--global` | Install to `/usr/local/bin` only (requires root) |
| `--all` | Install to both locations (requires root) |
| (no flag) | Auto-detect: root→global, non-root→user (or prompt in interactive mode) |

```bash
# Explicit user-local install (even when running as root)
sudo ./install.sh --user

# Explicit system-wide install
sudo ./install.sh --global

# Install to both locations
sudo ./install.sh --all

# With curl (non-interactive)
curl -fsSL URL | bash -s -- --user
curl -fsSL URL | sudo bash -s -- --global
```

### Non-Interactive Configuration

For automated installations, provide configuration via CLI arguments:

```bash
# Gokapi backend
curl -fsSL URL | bash -s -- --backend gokapi --url https://gokapi.example.com --api-key SECRET

# Local backend
curl -fsSL URL | bash -s -- --backend local --storage /path/to/bundles

# Combined with location flag
curl -fsSL URL | bash -s -- --user --backend local
```

Or via environment variables:

```bash
export CAC_BACKEND=gokapi
export CAC_GOKAPI_URL=https://gokapi.example.com
export CAC_GOKAPI_API_KEY=your-api-key
curl -fsSL URL | bash
```

### Manual Install from Repository

```bash
git clone https://github.com/BPMspaceUG/bpm-CodingAgentConfigCopy.git
cd bpm-CodingAgentConfigCopy
./install.sh
```

### Uninstall

```bash
# User-local
./uninstall.sh

# System-wide
sudo ./uninstall.sh

# Complete removal including config
./uninstall.sh --purge
```

## Configuration

Before using cac, create a `.env` configuration file:

**User-local:** `~/.config/cac/.env` (takes precedence)
**System-wide:** `/etc/cac/.env` (fallback for all users)

```bash
# Copy the example and edit
cp .env.example ~/.config/cac/.env
chmod 600 ~/.config/cac/.env
```

### Config Precedence

If both user and system config exist, the **user config takes precedence** and a warning is shown:
```
ATTENTION: User config overrides central system config!
  Using:    /home/user/.config/cac/.env
  Ignoring: /etc/cac/.env
```

For centralized management, use only the system-wide config (`/etc/cac/.env`).

### Required Settings

```bash
# Backend: local or gokapi
CAC_BACKEND=local

# For local backend
CAC_LOCAL_STORAGE=/path/to/bundle/storage

# For gokapi backend
CAC_GOKAPI_URL=https://your-gokapi-instance.example.com
CAC_GOKAPI_API_KEY=your-api-key-here
CAC_GOKAPI_EXPIRY_DAYS=7  # Max 7 days (enforced for security)
```

### Bundle Expiration (Gokapi Backend)

For security, all bundles uploaded to Gokapi have a maximum TTL of 7 days:
- Values > 7 are automatically capped to 7 with a warning
- Value 0 (unlimited) is treated as 7 days
- Expired bundles are automatically deleted by Gokapi

## Usage

Every command prints a version banner (`cac v<VERSION>`) as the first line of output. Use `cac --version` for version-only output.

### Push (Upload) Configuration

```bash
# Bundle and upload current user's config (one bundle per tool)
cac push

# Bundle only a specific tool's config
cac push claude                 # Positional argument
cac push --tool codex           # Flag syntax
cac push -t gemini              # Short flag

# Preview what would be bundled (no upload)
cac push --dry-run

# Bundle another user's config (requires root)
sudo cac push --user ubuntu
```

### Pull (Download) Configuration

```bash
# Download and apply the newest bundle per tool, regardless of who uploaded it
cac pull

# Filter by tool, or narrow to bundles uploaded by a specific user
cac pull --tool claude
cac pull claude          # same: a tool name as argument means --tool
cac pull --user bob

# Apply to another user (requires root)
sudo cac pull --user bob

# Pull to ALL users with AI tool configs (requires root)
sudo cac pull --all

# Give every such user rob's bundles (requires root)
sudo cac pull --all --user rob
```

Without `--tool`, both `cac push` and `cac pull` operate **per tool** — they loop over every supported tool (`claude`, `codex`, `gemini`, `mistral`):

- **`cac push`** creates one **per-tool** bundle (`…_claude_…`, `…_codex_…`, …) for each tool that has config on disk. It never aborts on a single tool's failure — tools with valid credentials are still uploaded, failures are reported, and it exits non-zero only if nothing was uploaded (or an upload failed). Combined `…_all_…` bundles are no longer created.
- **`cac pull`** fetches and applies the newest bundle for each tool. Tools with no bundle are skipped with a warning. For migration safety it falls back to the newest legacy `…_all_…` bundle for any tool that has no per-tool bundle yet (this read-side fallback is kept for at least one release cycle).

`cac pull` does **not** run credential checks — checks are a push-time concern (and can be skipped with `--skip-check`). Use `--tool` to operate on a single tool, or `--user` (root) to target another user.

Before applying a tool's bundle, `cac pull` compares that tool's installed CLI with the newest published version (the same lookup as `cac env status --check-updates`). If the CLI is older, it prints a warning on stderr with both versions and `cac env update <tool>`, then pulls anyway; the exit status is unchanged. An outdated CLI can fail with errors that look like an expired token or an unsupported model (#83). Tools that are not installed or have no published version (offline, Mistral Vibe, OpenCode) get no warning. `--skip-version-check` skips the lookup, e.g. offline. The check looks at the CLI on the PATH of whoever runs `cac pull`: with `sudo cac pull --user …` or `--all` that is root's CLI, not a user-local install of the target user.

The three source semantics are distinct:

- **no `--user`** — uploader-agnostic: applies the newest bundle **per tool**, regardless of who uploaded it.
- **`--user <UPLOADER>`** — narrows the source to bundles **uploaded by** that user (targeting another user's home requires root).
- **`--all`** — root-only per-local-user discovery + fan-out: scans `/home/*` and `/root` for users with AI tool config directories (`.claude`, `.codex`, `.gemini`, `.vibe`, `.config/opencode`, `.local/share/opencode`) or files (`.claude.json`) and applies to each discovered user the newest bundle **per tool** that this user uploaded. `--all --user <UPLOADER>` applies UPLOADER's bundles to every discovered user instead (e.g. one login shared by all host users). Users without matching bundles are skipped.

### List Bundles

```bash
# List all available bundles
cac list

# Filter by tool or user
cac list --tool codex
cac list --user ubuntu
cac list --tool claude --user deploy
```

### Pull Specific Bundle

```bash
# By name or partial match
cac pull CodingAgentConfig_myhost_user_claude_250111-120000.zip
cac pull mybundle
```

A bare tool name (`claude`, `codex`, `gemini`, `mistral`, `opencode`) is not a bundle name: `cac pull codex` pulls the newest codex bundle, like `--tool codex`. If a partial name matches several bundles, `cac pull` stops and lists them.

**Note:** `cac get` is a silent alias for `cac pull` and works identically.

### Check/Test Credentials

The `check` command verifies that AI tool credentials work. Codex uses a lightweight built-in auth probe (`codex login status`) that is instant and consumes no API tokens; the other tools run their CLI with a short test prompt. A spinner shows progress during the check (up to 30 seconds per tool).

```bash
# Verify all configured tools for current user
cac check

# Verify specific tool only
cac check claude
cac check codex
cac check gemini
cac check mistral

# Verify another user's credentials (requires root)
sudo cac check --user ubuntu
```

**Note:** `cac test` is an alias for `cac check` for backward compatibility.

Results are cached for 5 minutes to avoid repeated checks.

### Self-Update

```bash
# Update cac to the latest version
cac update

# Check if an update is available (without installing)
cac update --check

# System-wide update (requires root)
sudo cac update
```

### Push with Credential Verification

By default, `cac push` runs credential verification before uploading. Use `--skip-check` to bypass:

```bash
# Normal push (runs check first, aborts if any tool fails)
cac push

# Push only Claude, with credential check
cac push --tool claude

# Skip credential verification (for emergency uploads)
cac push --skip-check
```

### Manage AI Tool Environments

The `env` subcommand installs, updates, and checks status of AI coding tool environments.

```bash
# Show status of all AI tools
cac env status

# Machine-readable status (tab-separated)
cac env status --parseable

# Install tools interactively (prompts for selection)
cac env install

# Install specific tool
cac env install claude
cac env install codex
cac env install gemini
cac env install mistral
cac env install continuous-claude

# Install with --yes to skip confirmation prompts
cac env install claude --yes

# Install Claude Code with tmux teammate mode
cac env install claude --tmux

# Global scope (requires root)
sudo cac env install --global             # Interactive tool selection
sudo cac env install claude --global      # Install specific tool globally

# Update tools
cac env update              # Update all installed tools
cac env update codex        # Update specific tool
```

**Scope flags:**

| Flag | Behavior |
|------|----------|
| `--user` | User-local install (default). npm tools use `~/.local` prefix |
| `--global` | System-wide install (requires root). npm tools use global prefix |
| `--yes`, `-y` | Skip confirmation prompts (for curl-based installers) |
| `--tmux` | Set Claude Code `teammateMode: "tmux"` in `settings.json` (install only) |

**Codex CLI installed with `--global`:** update it with `sudo cac env update codex --global` (or plain `cac env update codex`, which escalates via sudo). Decline Codex's own in-app "Update now" prompt: it runs `npm install -g @openai/codex` as your user against the root-owned system-wide install and fails with `EACCES`. `cac env check codex` shows this as a `self_update` warning for users who cannot write the install.

The `--tmux` flag configures Claude Code to display agent teammates as tmux panes instead of background processes. Requires tmux to be installed; logs a warning and skips `teammateMode` if tmux is missing.

`CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1` is set in `settings.json` during Claude Code install (requires `python3` for JSON merge; logs a warning if unavailable).

#### Health Check and Repair

```bash
# Health-check all installed AI tools
cac env check

# Health-check a specific tool
cac env check claude

# Machine-readable output
cac env check --parseable

# Repair all detected issues (prompts for confirmation)
cac env repair

# Auto-repair without prompts
cac env repair --yes

# Repair a specific tool only
cac env repair codex
```

#### Predefined Skills

```bash
# Install predefined Claude Code skills
cac env skills

# List predefined skills without installing
cac env skills --list
```

**Note:** Scope flags control npm install prefix. Curl-based installers (Claude, continuous-claude) use their own install logic and may install to different locations.

**Tools registry:**

| Tool | Install Method | Optional |
|------|---------------|----------|
| Claude Code | curl installer | No |
| Codex CLI | npm | No |
| Gemini CLI | npm | No |
| continuous-claude | curl installer | Yes |
| Mistral Vibe | curl installer | No |

**Automated installation with cac installer:**

```bash
# Install cac + AI tools for current user (non-interactive)
curl -fsSL URL | CAC_ENV_INSTALL=user bash

# Install cac + AI tools system-wide (non-interactive)
curl -fsSL URL | CAC_ENV_INSTALL=global sudo bash
```

### Manage Skill Libraries

The `skill` subcommand installs, updates, and lists Claude Code skill libraries from Git repositories.

```bash
# Install a skill library from a Git URL
cac skill install https://github.com/BPMspaceUG/bpm-claude-global-agent-skill-library.git

# Install system-wide (requires root)
sudo cac skill install https://github.com/example/skills.git --global

# List installed skill libraries
cac skill list

# Show libraries with update info
cac skill status

# Update all installed skill libraries
cac skill update

# Update a specific library
cac skill update my-library

# Skip confirmation prompts
cac skill update --yes
```

### Help

```bash
cac --help
cac --version
```

## Bundle Naming Convention

Bundles follow a 5-segment naming pattern:
```
CodingAgentConfig_<HOST>_<USER>_<TOOL>_<YYMMDD-HHMMSS>.zip
```

- `TOOL` is the tool filter used during push (e.g., `claude`, `codex`, `gemini`, `mistral`, or `all` for all tools).
- Hostnames, usernames, and tool names must not contain underscores, as underscores are field delimiters.

Example: `CodingAgentConfig_prod-server-01_ubuntu_all_250111-143022.zip`

Old 4-segment bundles (without the TOOL field) are still recognized during pull and list operations for backward compatibility.

## Configuration Files Managed

### Credential Files (portable across hosts)

| Tool | Files |
|------|-------|
| Claude Code | `.claude.json`, `.claude/.credentials.json` |
| Codex CLI | `.codex/auth.json` |
| Gemini CLI | `.gemini/oauth_creds.json`, `.gemini/google_accounts.json`, `.gemini/settings.json`, `.gemini/state.json`, `.gemini/installation_id`, `.config/gcloud/application_default_credentials.json` |
| Mistral Vibe | `.vibe/.env`, `.vibe/config.toml` |
| OpenCode | `.local/share/opencode/auth.json`, `.config/opencode/opencode.json` |

### Settings Files (host+user-specific, NOT portable)

| Tool | Files |
|------|-------|
| Claude Code | `.claude/settings.json` |

Settings are always included in `cac push` bundles but only extracted by `cac pull` when the bundle's hostname **AND** username match the target system. This prevents host-specific configuration (e.g. `teammateMode: "tmux"`, agent teams env vars) from being overwritten by bundles originating from different hosts.

**Merge, never replace (#167).** When a live `~/.claude/settings.json` exists, `cac pull` merges the bundled file into it instead of replacing it. The live file is the base: the bundle only adds top-level keys the live file lacks, and inside a top-level object (`env`, `enabledPlugins`, `extraKnownMarketplaces`, `permissions` …) only the entries it lacks, each taken whole; one setting is never assembled from two files, and `statusLine` is always kept whole. `hooks` become a per-event union, and a bundled hook entry adds only the hooks not yet present under the same matcher (same command, or the same hook object when it has no command), so repeated pulls never duplicate a hook. Nothing local is ever removed, so hooks added after the push (guards, statusLine, plugins, env) survive. The pull prints what it added; the previous file is kept as `settings.json.backup<timestamp>`. Without `jq`, when either file is not valid JSON, or when a `hooks` section has an unexpected shape, the live file is left untouched and the reason is printed. Without a live file, the bundled file is installed as is. `cac env install claude` deep-merges only its own `env`/`teammateMode` snippet and never touches `hooks`.

`.claude.json` is half login, half host state (`mcpServers`, `projects`, `machineID`, `userID`). From a bundle of another host or user, `cac pull` takes only the login (`oauthAccount`) and keeps everything else in the local file (#136). If there is no local file yet, the bundled one is installed; from a same-host+same-user bundle the file is replaced as before. The merge needs `jq`: without it, if either file is not valid JSON, or if the bundled file has no `oauthAccount`, the local file is left untouched and `cac pull` says why.

**Note:** Host+user matching relies on the bundle filename convention (`CodingAgentConfig_<HOST>_<USER>_<TOOL>_<TIMESTAMP>.zip`). If a bundle is renamed or pulled by Gokapi file ID instead of its original filename, settings extraction is skipped as a safety measure.

### Sharing a Claude login across hosts

A Claude or Codex subscription login is an OAuth session: a short-lived access
token plus a refresh token. `cac` copies the session as it was at `cac push`.
The refresh token can be used **once**. Each refresh returns a new refresh
token and invalidates the old one (Issue #141).

What follows from that:

- **The copy that refreshes first wins.** Every other copy keeps the old
  refresh token, which is now dead. That copy works until its access token
  expires, then its refresh is rejected. Claude Code empties
  `.claude/.credentials.json` and shows `Login expired · Please run /login`.
- **Claude refreshes often.** The access token lives for about 8 hours, so a
  Claude bundle is typically stale a few hours after the push, once the source
  host has used Claude again. Observed 2026-11-08 on contabo04 and 2026-11-09 on
  contabo03 with bundles from ICO-ROB-01.
- **Codex refreshes rarely.** Codex refreshes when `last_refresh` in
  `~/.codex/auth.json` is older than about 8 days, or after a 401. Its tokens
  rotate the same way. OpenAI documents that one `auth.json` copy belongs to one
  machine or one serialized job stream, and that you should reseed from a
  trusted machine when the refresh stops working
  ([Codex CI/CD auth](https://learn.chatgpt.com/docs/auth/ci-cd-auth)). Shared
  Codex bundles therefore break about every 8 days, not every few hours.

What `cac` does about it:

- `cac pull` never installs an empty Claude session (source was logged out)
  and never replaces a working local Claude login with a bundled session whose
  access token has already expired. When nothing usable exists locally, it
  applies the expired session (it still works if the source has not refreshed
  since) and warns, naming the source host.
- `cac check claude` explains a dead local session (tokens wiped or expired)
  instead of printing a bare `FAILED`.

Supported flows:

1. **Move, don't share (default).** Use the login on one host at a time. After
   using Claude on the source, run `cac push` there and `cac pull` on the target
   right away. The source copy dies at its next refresh. Log in again there or
   pull back.
2. **Hosts log in, containers use the token** ([ADR 0001](docs/adr/0001-hosts-login-containers-token.md)).
   Every host (contabo03, ICO-ROB-01, laptops) runs on the interactive login
   above; that is what Remote Control needs. The long-lived token from
   `claude setup-token` belongs only in containers that call Claude at runtime
   (reports, reviews, AI inside the product we build); how a container gets it
   is the contract in the `c-bpm-sk-subscription-login` skill, summarised in
   the ADR. Never set the token in a host shell: it takes precedence over the
   login and can only make model requests, so Remote Control and claude.ai
   connectors stop working there
   ([Claude Code authentication](https://code.claude.com/docs/en/authentication.md#generate-a-long-lived-token)).
   `cac` neither bundles nor expects the token.
3. **Codex:** an API key login (`OPENAI_API_KEY`) does not use a refresh
   token. For a ChatGPT login, use the move flow above.

## Security

- User `.env` file must have 600 permissions (owner read/write only)
- System `.env` file (`/etc/cac/.env`) allows 644 for shared access
- Extracted configuration files are set to 600 permissions
- ZIP extraction validates against path traversal attacks (zip-slip protection)
- Credentials are never logged or echoed
- Temporary files use secure permissions and are cleaned up
- Settings files are host+user-guarded: only extracted when bundle origin matches target

## Installation Paths

| Mode | Binary | Libraries | Config |
|------|--------|-----------|--------|
| User-local | `~/.local/bin/cac` | `~/.local/lib/cac/` | `~/.config/cac/.env` |
| System-wide | `/usr/local/bin/cac` | `/usr/local/lib/cac/` | `/etc/cac/.env` |

## Development

### Running Tests

```bash
# Install test dependencies
sudo apt-get install zip unzip

# Run all tests
./tests/run_tests.sh

# Run specific test suite
./tests/test_bundle.sh
./tests/test_security.sh
./tests/test_integration.sh
./tests/test_env_settings.sh
```

### Linting

The lint gate is these two ShellCheck invocations. Both must exit 0 before a commit; there is no GitHub CI, the gate runs locally (#162):

```bash
shellcheck --severity=error bin/cac lib/*.sh install.sh uninstall.sh .claude/hooks/*.sh
shellcheck --severity=error tests/*.sh
```

The split into two invocations is intentional: the fully-combined single invocation (sources plus `tests/*.sh` in one argument set) is not a practical measured baseline, because it does not terminate on a loaded host.

## License

MIT
