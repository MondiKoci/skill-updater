#!/usr/bin/env python3
"""Cross-platform audit script for installed Antigravity skills and plugins."""

import argparse
import datetime
import json
import os
import pathlib
import re
import subprocess
import urllib.request


def check_frontmatter_and_links(skill_md: pathlib.Path) -> list[str]:
    issues = []
    if not skill_md.is_file():
        return ["Missing SKILL.md"]
    content = skill_md.read_text(encoding="utf-8", errors="replace")
    m = re.match(r"^---\r?\n(.*?)\r?\n---", content, re.DOTALL)
    if not m:
        issues.append("Missing YAML frontmatter")
    else:
        fm = m.group(1)
        if not re.search(r"(?m)^name:\s*\S+", fm):
            issues.append("Missing frontmatter 'name'")
        if not re.search(r"(?m)^description:\s*\S+", fm):
            issues.append("Missing frontmatter 'description'")

    # Strip fenced code blocks so example links inside code samples are ignored
    content_no_code = re.sub(r"```.*?```", "", content, flags=re.DOTALL)
    link_pattern = re.compile(
        r"\[[^\]]+\]\((?!https?://|mailto:|#|file://|customization://|conversation://)([^)#\s]+)"
    )
    for match in link_pattern.finditer(content_no_code):
        rel = match.group(1)
        target = (skill_md.parent / rel).resolve()
        if not target.exists():
            issues.append(f"Broken relative link: {rel}")
    return issues


def get_git_info(dir_path: pathlib.Path, no_network: bool = False):
    if not (dir_path / ".git").exists():
        return None
    try:
        head = subprocess.check_output(
            ["git", "-C", str(dir_path), "rev-parse", "HEAD"],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=5,
        ).strip()
        remote_hash = ""
        if not no_network:
            remote_lines = subprocess.check_output(
                ["git", "-C", str(dir_path), "ls-remote", "origin", "HEAD"],
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=5,
            ).splitlines()
            remote_hash = remote_lines[0].split()[0] if remote_lines else ""
        return {
            "local_hash": head[:8],
            "remote_hash": remote_hash[:8] if remote_hash else ("offline" if no_network else "unknown"),
            "update_available": bool(remote_hash and remote_hash != head),
        }
    except Exception:
        return None


def get_ls_plugins() -> dict:
    csrf = os.environ.get("ANTIGRAVITY_CSRF_TOKEN", "")
    if not csrf:
        return {}
    addr = os.environ.get("ANTIGRAVITY_LS_ADDRESS", "localhost:5387")
    url = f"http://{addr}/exa.language_server_pb.LanguageServerService/GetAllPlugins"
    try:
        req = urllib.request.Request(
            url,
            data=b"{}",
            headers={"Content-Type": "application/json", "x-codeium-csrf-token": csrf},
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=4) as resp:
            payload = json.loads(resp.read().decode("utf-8"))
        out = {}
        for p in payload.get("plugins") or []:
            p_path = p.get("path", "")
            dir_name = re.split(r"[/\\]", p_path.rstrip("/\\"))[-1] if p_path else p.get("name", "")
            if dir_name:
                out[dir_name] = p
        return out
    except Exception:
        return {}


def main():
    parser = argparse.ArgumentParser(description="Audit installed Antigravity skills.")
    parser.add_argument("--stale-days", type=int, default=30)
    parser.add_argument("--workspace-path", type=str, default="")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--no-network", action="store_true")
    args = parser.parse_args()

    now = datetime.datetime.now(datetime.timezone.utc)
    home = pathlib.Path.home()
    results = []

    # 1. skills.sh lockfile & ~/.agents/skills
    lock_file = home / ".agents" / ".skill-lock.json"
    locked = set()
    if lock_file.is_file():
        try:
            lock_data = json.loads(lock_file.read_text(encoding="utf-8"))
        except Exception:
            lock_data = {}
        for s_name, s_info in (lock_data.get("skills") or {}).items():
            locked.add(s_name)
            s_dir = home / ".agents" / "skills" / s_name
            s_md = s_dir / "SKILL.md"
            updated_str = s_info.get("updatedAt")
            if updated_str:
                updated_at = datetime.datetime.fromisoformat(updated_str.replace("Z", "+00:00"))
            elif s_md.is_file():
                updated_at = datetime.datetime.fromtimestamp(s_md.stat().st_mtime, datetime.timezone.utc)
            else:
                updated_at = now
            age_days = round((now - updated_at).total_seconds() / 86400, 1)

            update_available = False
            upstream_status = "Offline (skipped)" if args.no_network else "unchecked"
            if not args.no_network and s_info.get("sourceType") == "github" and s_info.get("source"):
                skill_folder = re.sub(r"/SKILL\.md$", "", s_info.get("skillPath", ""))
                url = f"https://api.github.com/repos/{s_info['source']}/commits?path={skill_folder}&per_page=1"
                try:
                    req = urllib.request.Request(url, headers={"User-Agent": "Antigravity-Skill-Updater"})
                    with urllib.request.urlopen(req, timeout=5) as resp:
                        commits = json.loads(resp.read().decode("utf-8"))
                        if commits:
                            c_date_str = commits[0]["commit"]["committer"]["date"]
                            c_date = datetime.datetime.fromisoformat(c_date_str.replace("Z", "+00:00"))
                            c_sha = commits[0]["sha"][:8]
                            if c_date > updated_at + datetime.timedelta(minutes=1):
                                update_available = True
                                upstream_status = f"Newer commit {c_sha} ({c_date.strftime('%Y-%m-%d')})"
                            else:
                                upstream_status = f"Up to date ({c_sha})"
                except Exception:
                    upstream_status = "GitHub check skipped"

            issues = check_frontmatter_and_links(s_md)
            status = (
                "UPDATE_AVAILABLE"
                if update_available
                else "BROKEN_LINKS"
                if issues
                else "STALE"
                if (age_days >= args.stale_days and not upstream_status.startswith("Up to date"))
                else "UP_TO_DATE"
            )
            results.append({
                "skill": s_name,
                "source": f"skills.sh ({s_info.get('source')})",
                "location": str(s_dir),
                "versionOrHash": (s_info.get("skillFolderHash") or "n/a")[:8],
                "ageDays": age_days,
                "status": status,
                "upstreamInfo": upstream_status,
                "issues": "; ".join(issues),
                "updateCommand": f"npx skills add {s_info.get('source')}@{s_name} -g -y",
            })

    # Unlocked skills in ~/.agents/skills
    agents_skills_dir = home / ".agents" / "skills"
    if agents_skills_dir.is_dir():
        for s_dir in sorted(agents_skills_dir.iterdir()):
            if not s_dir.is_dir() or s_dir.name in locked:
                continue
            s_md = s_dir / "SKILL.md"
            mtime = s_md.stat().st_mtime if s_md.is_file() else s_dir.stat().st_mtime
            last_mod = datetime.datetime.fromtimestamp(mtime, datetime.timezone.utc)
            age_days = round((now - last_mod).total_seconds() / 86400, 1)
            git_info = get_git_info(s_dir, no_network=args.no_network)
            issues = check_frontmatter_and_links(s_md)
            status = (
                "UPDATE_AVAILABLE"
                if (git_info and git_info["update_available"])
                else "BROKEN_LINKS"
                if issues
                else "STALE"
                if age_days >= args.stale_days
                else "UP_TO_DATE"
            )
            results.append({
                "skill": s_dir.name,
                "source": "global (.agents/skills)",
                "location": str(s_dir),
                "versionOrHash": git_info["local_hash"] if git_info else "local",
                "ageDays": age_days,
                "status": status,
                "upstreamInfo": f"Remote: {git_info['remote_hash']}" if git_info else "No lockfile or git remote",
                "issues": "; ".join(issues),
                "updateCommand": f'git -C "{s_dir}" pull' if git_info else "npx skills update",
            })

    # 2. Standalone Global & Workspace Skills
    standalone_roots = [("global (.gemini/config/skills)", home / ".gemini" / "config" / "skills")]
    if args.workspace_path:
        ws = pathlib.Path(args.workspace_path)
        if ws.is_dir():
            for sub in (".agents/skills", ".agent/skills", "_agents/skills", "_agent/skills"):
                p = ws / sub
                if p.is_dir():
                    standalone_roots.append((f"workspace ({sub})", p))

    for label, root_path in standalone_roots:
        if not root_path.is_dir():
            continue
        for s_dir in sorted(root_path.iterdir()):
            if not s_dir.is_dir():
                continue
            s_md = s_dir / "SKILL.md"
            mtime = s_md.stat().st_mtime if s_md.is_file() else s_dir.stat().st_mtime
            last_mod = datetime.datetime.fromtimestamp(mtime, datetime.timezone.utc)
            age_days = round((now - last_mod).total_seconds() / 86400, 1)
            git_info = get_git_info(s_dir, no_network=args.no_network)
            issues = check_frontmatter_and_links(s_md)
            status = (
                "UPDATE_AVAILABLE"
                if (git_info and git_info["update_available"])
                else "BROKEN_LINKS"
                if issues
                else "STALE"
                if age_days >= args.stale_days
                else "UP_TO_DATE"
            )
            results.append({
                "skill": s_dir.name,
                "source": label,
                "location": str(s_dir),
                "versionOrHash": git_info["local_hash"] if git_info else "local",
                "ageDays": age_days,
                "status": status,
                "upstreamInfo": f"Remote: {git_info['remote_hash']}" if git_info else "Local skill",
                "issues": "; ".join(issues),
                "updateCommand": f'git -C "{s_dir}" pull' if git_info else "Manual review of SKILL.md",
            })

    # 3. Plugin-bundled skills
    ls_plugins = get_ls_plugins()
    plugins_root = home / ".gemini" / "config" / "plugins"
    if plugins_root.is_dir():
        for p_dir in sorted(plugins_root.iterdir()):
            if not p_dir.is_dir():
                continue
            pj_path = p_dir / "plugin.json"
            iv_path = p_dir / "installed_version.json"
            pj_version = None
            iv_version = None
            if pj_path.is_file():
                try:
                    pj_version = json.loads(pj_path.read_text(encoding="utf-8")).get("version")
                except Exception:
                    pass
            if iv_path.is_file():
                try:
                    iv_version = json.loads(iv_path.read_text(encoding="utf-8")).get("version")
                except Exception:
                    pass

            version = pj_version or iv_version or "unversioned"
            version_mismatch = bool(pj_version and iv_version and pj_version != iv_version)
            git_info = get_git_info(p_dir, no_network=args.no_network)
            ls_info = ls_plugins.get(p_dir.name) or {}
            marketplace_id = (ls_info.get("installedFrom") or {}).get("id", "")

            skills_folder = p_dir / "skills"
            if skills_folder.is_dir():
                for sf in sorted(skills_folder.rglob("SKILL.md")):
                    s_name = p_dir.name if sf.parent == skills_folder else sf.parent.name
                    last_mod = datetime.datetime.fromtimestamp(sf.stat().st_mtime, datetime.timezone.utc)
                    age_days = round((now - last_mod).total_seconds() / 86400, 1)
                    issues = check_frontmatter_and_links(sf)
                    status = (
                        "UPDATE_AVAILABLE"
                        if ((git_info and git_info["update_available"]) or version_mismatch)
                        else "BROKEN_LINKS"
                        if issues
                        else "STALE"
                        if age_days >= args.stale_days
                        else "UP_TO_DATE"
                    )
                    if marketplace_id:
                        upstream = f"Marketplace ({marketplace_id})"
                        up_cmd = f"Reinstall Marketplace ID: {marketplace_id}"
                    elif git_info:
                        upstream = f"Git ({git_info['remote_hash']})"
                        up_cmd = f'git -C "{p_dir}" pull'
                    else:
                        upstream = "Local plugin"
                        up_cmd = f"Manual update ({p_dir.name})"

                    results.append({
                        "skill": s_name,
                        "source": f"plugin:{p_dir.name}",
                        "location": str(sf.parent),
                        "versionOrHash": version,
                        "ageDays": age_days,
                        "status": status,
                        "upstreamInfo": upstream,
                        "issues": "; ".join(issues),
                        "updateCommand": up_cmd,
                    })

    if args.json:
        print(json.dumps(results, indent=2))
    else:
        print(
            f"=== Antigravity Installed Skills Audit ({len(results)} skills, threshold={args.stale_days}d) ==="
        )
        for r in results:
            print(
                f"[{r['status']}] {r['skill']} ({r['source']}) | v/hash={r['versionOrHash']} | age={r['ageDays']}d | {r['upstreamInfo']}"
                + (f" | Issues: {r['issues']}" if r["issues"] else "")
            )


if __name__ == "__main__":
    main()
