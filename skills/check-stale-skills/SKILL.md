---
name: check-stale-skills
description: >-
  Audits all installed Antigravity skills and plugin-bundled skills to find stale skills,
  available upstream updates (via skills.sh lockfile, Git remotes, or Marketplace plugins),
  and broken references. Use this skill whenever the user asks to check, audit, refresh,
  or update installed skills or find outdated/stale skills.
---

# Check Stale & Updatable Skills

Use this skill to inspect every skill installed across the user's machine and active workspace, identify skills that have upstream updates or are stale, and help the user update them cleanly.

## Discovery Sources Audited

1. **Skills CLI (`skills.sh`) Lockfile & Directory**
   - Lockfile: `~/.agents/.skill-lock.json`
   - Installed skills: `~/.agents/skills/<name>/SKILL.md`
   - Compares the recorded `skillFolderHash` and `updatedAt` timestamp against the latest upstream GitHub commit on the skill path via the GitHub API.
2. **Standalone Global & Workspace Skills**
   - Global: `~/.gemini/config/skills/<name>/SKILL.md` and unlocked directories in `~/.agents/skills/`
   - Workspace: `.agents/skills/<name>/SKILL.md` (and `.agent/skills/`, `_agents/skills/`, `_agent/skills/`)
   - Checks whether the skill directory is a Git repository (comparing `HEAD` vs upstream remote), verifies YAML frontmatter (`name`, `description`), checks file modification age (`StaleDays`, default `30`), and checks for broken relative links (`scripts/`, `references/`, `resources/`, `examples/`).
3. **Plugin-Bundled Skills**
   - Global plugins: `~/.gemini/config/plugins/<plugin>/skills/<name>/SKILL.md` and Language Server `GetAllPlugins` RPC (when available).
   - Checks `plugin.json` version vs `installed_version.json`, checks Git remotes if cloned, inspects last-modified timestamps, and resolves Marketplace IDs for updates.

---

## Step 1: Run the Skill Audit Script

Locate the bundled audit script relative to **this skill's directory** (`<skill-dir>` is the directory containing this `SKILL.md` file — do not hardcode `~/.gemini/config/plugins/skill-updater`, since Marketplace plugins may be installed under a hashed directory name and `skills.sh` installs into `~/.agents/skills/check-stale-skills/`):

- **Windows (PowerShell)**: [check_skills.ps1](./scripts/check_skills.ps1)
- **macOS / Linux / Cross-Platform (Python 3)**: [check_skills.py](./scripts/check_skills.py)

### PowerShell (Windows)
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\check_skills.ps1" -StaleDays 30
```
*(Optional flags: `-WorkspacePath "<path>"`, `-Json`, `-NoNetwork`.)*

### Python 3 (macOS / Linux / Windows)
```bash
python3 "<skill-dir>/scripts/check_skills.py" --stale-days 30
```
*(Optional flags: `--workspace-path "<path>"`, `--json`, `--no-network`.)*

---

## Step 2: Interpret the Statuses

Each discovered skill is classified with one of the following statuses:

- **`UPDATE_AVAILABLE`**:
  - For `skills.sh` skills: The latest upstream GitHub commit on the skill path is newer than the locally recorded `updatedAt`.
  - For Git-backed skills/plugins: `git ls-remote origin HEAD` differs from local `HEAD`.
  - For Plugins: `plugin.json` version differs from `installed_version.json`.
- **`BROKEN_LINKS`**:
  - `SKILL.md` is missing required YAML frontmatter (`name`, `description`) or contains relative Markdown links to missing local files (`scripts/...`, `references/...`, etc.).
- **`STALE`**:
  - The skill's `SKILL.md` (or `updatedAt` in `.skill-lock.json`) has not been updated within the threshold (default: `30` days) and has no verified upstream match confirming it is current.
- **`UP_TO_DATE`**:
  - Upstream check confirms the installation is current, or the skill was updated within the threshold and passes all health checks.

---

## Step 3: Present Findings & Update Skills

1. **Summarize clearly**: Present a Markdown table grouping skills by status (`UPDATE_AVAILABLE`, `BROKEN_LINKS`, `STALE`, `UP_TO_DATE`), including:
   - Skill Name & Scope (`skills.sh`, `plugin:<name>`, `global`, `workspace`)
   - Installed Version / Hash / Age (in days)
   - Upstream Status & Issues
   - Recommended Action
2. **Perform updates (with user confirmation or when requested)**:
   - **`skills.sh` skills**:
     - Update all: `npx skills update`
     - Or update a specific skill: `npx skills add <source>@<skill-name> -g -y`
   - **Git-backed standalone skills or plugins**:
     - `git -C "<skill-or-plugin-dir>" pull --ff-only`
   - **Marketplace plugins**:
     - Re-run `InstallCustomization` via the Language Server Connect RPC (using the `installedFrom.id` reported in the audit) or update from the Antigravity Plugins Manager UI.
   - **Stale local/custom skills**:
     - Highlight any outdated instructions, deprecated model names, or broken relative links in `SKILL.md` and offer to refresh them directly.
