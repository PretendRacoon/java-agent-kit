# Changelog

## 0.1.3

- Replace the /agents check in the README with a question to Claude.
- Rewrite repository history to a single public author identity.

## 0.1.2 - 2026-12-21

- **Build gate:** detects changed Java, build and resource files itself with a checksum, so edits made through the shell (`sed -i`, code generators) now trigger it too. It builds once the first time Claude finishes in a project, and also reacts to edits you make yourself.

## 0.1.1 - 2026-12-17

Documentation and packaging only; the scripts are unchanged from 0.1.0.

- README: a "Before you start" section (Claude Code is not part of the free claude.ai plan, and the kit does nothing in claude.ai chat or Projects), unzip-or-clone install with full paths, and step-by-step Windows (WSL) setup.
- Added `.gitattributes` so the scripts keep LF line endings when cloned on Windows.
- Troubleshooting: the CRLF symptom.

## 0.1.0 - 2026-12-17

First release.

- **Build gate** (Stop hook): runs the project's compile and tests when Claude finishes after editing Java or build files, blocks with a trimmed failure summary, gives up after 3 blocked attempts in 30 minutes. Maven and Gradle, wrapper or not, with monorepo build-directory detection. Timeouts, a missing build tool and a missing `jq` never block.
- **Syntax check** (PostToolUse hook): parse-only `javac` on each edited `.java` file.
- **Bash guard** (PreToolUse hook): denies force-push, publish, deploy and release goals, catastrophic `rm -rf` and credential-file reads; asks before destructive git commands.
- **Subagents:** `java-reviewer`, `java-test-writer` (test sources only, enforced by a hook), `java-upgrader`, `java-concurrency-auditor`.
- **`java-build` skill** and `java-detect.sh` for build tool, Java version and test-library detection.
- **Installer** with `--dry-run`, `--force`, `--no-claude-md` and `--uninstall`; merges into an existing `.claude/settings.json` and `CLAUDE.md` and is idempotent.
- Test suite (`tests/run-tests.sh`) and a GitHub Actions workflow for Ubuntu and macOS.
