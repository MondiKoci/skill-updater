# Skill Updater & Staleness Checker (`skill-updater`)

A dual-compatible **Google Antigravity plugin** and **`skills.sh` skill** that audits all installed agent skills and plugin bundles to detect upstream updates, stale skills, missing frontmatter, and broken relative links.

## What It Audits

- **`skills.sh` / Skills CLI (`~/.agents/skills` & `~/.agents/.skill-lock.json`)** — Compares installed skill timestamps/hashes against the latest upstream GitHub commits.
- **Standalone Global & Workspace Skills (`~/.gemini/config/skills`, `.agents/skills`, `.agent/skills`, `_agents/skills`, `_agent/skills`)** — Checks Git remote drift (`HEAD` vs `origin/HEAD`), modification age, YAML frontmatter validity, and broken relative Markdown links.
- **Antigravity Plugin-Bundled Skills (`~/.gemini/config/plugins/*/skills`)** — Inspects `plugin.json` vs `installed_version.json`, Git remotes, Marketplace metadata via the Language Server `GetAllPlugins` RPC, and skill freshness.

## Installation

### Option 1: Antigravity Plugin (CLI or Marketplace)
```bash
agy plugin install https://github.com/MondiKoci/skill-updater
```
*(Or install from the Antigravity Plugins Marketplace once listed.)*

### Option 2: `skills.sh` / Skills CLI
```bash
npx skills add MondiKoci/skill-updater -g
```

## Usage

Once installed, ask your agent:
- *"Check all my installed skills for updates or stale content"*
- *"Audit my global and workspace skills and update any outdated ones"*
- *"Show a freshness report of my installed skills and plugins"*

### Running the Audit Scripts Directly

**Windows (PowerShell):**
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "./skills/check-stale-skills/scripts/check_skills.ps1" -StaleDays 30
```
Flags: `-StaleDays <int>`, `-WorkspacePath "<path>"`, `-Json`, `-NoNetwork`.

**macOS / Linux / Cross-Platform (Python 3, zero dependencies):**
```bash
python3 "./skills/check-stale-skills/scripts/check_skills.py" --stale-days 30
```
Flags: `--stale-days <int>`, `--workspace-path "<path>"`, `--json`, `--no-network`.

## Audit Statuses

| Status | Meaning |
| :--- | :--- |
| `UPDATE_AVAILABLE` | Upstream GitHub commit, Git remote `HEAD`, or plugin version mismatch detected. |
| `BROKEN_LINKS` | Missing YAML frontmatter (`name` / `description`) or broken relative file link in `SKILL.md`. |
| `STALE` | Skill has not been updated within the threshold (default: 30 days) with no verified upstream match. |
| `UP_TO_DATE` | Verified current against upstream or recently updated with all health checks passing. |

## Repository Structure

```text
skill-updater/
├── plugin.json
├── README.md
├── LICENSE
├── assets/
│   └── logo.svg
└── skills/
    └── check-stale-skills/
        ├── SKILL.md
        └── scripts/
            ├── check_skills.ps1
            └── check_skills.py
```

## License

[MIT](./LICENSE)
