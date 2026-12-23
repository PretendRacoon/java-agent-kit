# Java Agent Kit

A drop-in setup for [Claude Code](https://code.claude.com) on Java projects. It adds four specialist subagents, a build gate that makes Claude run your real compile and tests before it can say "done", and a guard against the shell commands you never want an agent to run.

Works with Maven and Gradle (wrapper or not). One command installs it, one command removes it.


Demo: the build gate catches a failing test and blocks Claude from finishing. After 3 blocked attempts it stops and warns you.

https://github.com/user-attachments/assets/6f3486ce-eec8-4a41-bc2d-b376968f1060

> **Status: v0.1.3, early release.** The scripts have an automated test suite (300+ checks, `bash tests/run-tests.sh`) and were exercised against a real Gradle build. Please open an issue if a hook does not fire on your Claude Code version.

## What you get

| Piece | What it does |
|---|---|
| **Build gate** (Stop hook) | When Java or build files have changed, runs your compile and tests when Claude tries to finish. If they fail, Claude receives the trimmed failure and keeps working. After 3 blocked attempts in 30 minutes it lets go and warns you, so it can never loop. |
| **Syntax check** (PostToolUse hook) | A parse-only `javac` run on every edited `.java` file (a few hundred milliseconds, no classpath needed), so a missing semicolon is fixed immediately instead of at the end. |
| **Bash guard** (PreToolUse hook) | Blocks force-push, `deploy` / `release` / `publish` goals, `rm -rf /` and friends, and reading credential files through the shell. Asks for confirmation before `git reset --hard`, `git clean -f`, deleting remote branches and similar. |
| **4 subagents** | `java-reviewer`, `java-test-writer`, `java-upgrader`, `java-concurrency-auditor`. |
| **`java-build` skill** | Detects the build tool, wrapper, declared Java version, test libraries and the exact commands for compile, test and a single test. |
| **`CLAUDE.md` block** | About 40 lines of rules: never skip tests to get green, match the declared Java version, keep diffs small. |
| **Permissions** | Pre-approves the usual build and test commands and denies reading `.env`, `~/.m2/settings.xml`, SSH and cloud credentials. |

## Before you start

- **This kit is for [Claude Code](https://code.claude.com)**, the coding tool you run in a terminal, in the desktop app or in an IDE. It does nothing in the claude.ai chat window or inside a claude.ai Project.
- **Claude Code needs a paid plan or API credit:** Claude Pro, Max, Ultra, Team or Enterprise, or a Claude Console (API) account. [The free claude.ai plan does not include it.](https://code.claude.com/docs/en/setup#authenticate)
- **You need a Java project:** a folder that holds a `pom.xml` (Maven) or a `build.gradle` / `build.gradle.kts` (Gradle).

## Quick start

1. **Requirements:** Claude Code (see above), bash 3.2 or newer, [`jq`](https://jqlang.github.io/jq/), a JDK, and Maven or Gradle. On Windows use WSL ([steps below](#windows-wsl)).
2. **Get the kit and install it** into your Java project. Unzip the download anywhere (or `git clone https://github.com/PretendRacoon/java-agent-kit.git`), then run `install.sh` by its full path and give your project folder, the one that holds `pom.xml` or `build.gradle`:

   ```bash
   bash /path/to/java-agent-kit/install.sh /path/to/your/java/project
   ```

   Preview first with `--dry-run`. The installer never overwrites a file of yours without `--force`. An existing `.claude/settings.json` and `CLAUDE.md` are merged rather than replaced (the settings file is backed up first).
3. **Start Claude Code** in the project and accept the "trust this folder" prompt. Project hooks only run after you do.
4. **Check it loaded:** type `/hooks` (three hooks) and ask Claude "Which project subagents are loaded?" (4 subagents).
5. **Try it:** ask Claude to change a method so a test fails. When it finishes, the gate runs your tests and sends the failure back.

Remove everything again with `bash /path/to/java-agent-kit/install.sh /path/to/your/java/project --uninstall` (it keeps files you modified unless you pass `--force`).

### Windows (WSL)

The scripts are bash, so on Windows run all of this inside WSL (Windows Subsystem for Linux, which gives you an Ubuntu terminal):

1. Open PowerShell as administrator, run `wsl --install`, restart, then open **Ubuntu** from the Start menu. Everything below happens in that Ubuntu window.
2. Install the tools: `sudo apt update && sudo apt install -y jq openjdk-21-jdk maven` (swap `maven` for `gradle`, or drop it if your project has a `mvnw` or `gradlew` wrapper).
3. Install Claude Code in the Ubuntu window with `curl -fsSL https://claude.ai/install.sh | bash`, then run `claude` once and log in. Claude Code's own [Windows setup notes](https://code.claude.com/docs/en/setup#set-up-on-windows) cover WSL too.
4. Keep your Java project inside WSL (for example `~/myapp`). Builds there are much faster than in a folder under `/mnt/c`.
5. Your Windows files show up under `/mnt/c/`. If you unzipped the kit on your Desktop, install it with `bash /mnt/c/Users/<your-windows-name>/Desktop/java-agent-kit/install.sh ~/myapp` (when OneDrive syncs your Desktop the path is `/mnt/c/Users/<your-windows-name>/OneDrive/Desktop/...`). A zip unzipped with Windows "Extract All" often adds one extra folder level, so check the path with `ls`.

## How the gate works

```
Claude edits Foo.java ──► PostToolUse: javac parse check ──► syntax error? Claude fixes it now

Claude tries to finish ──► Stop hook: Java or build files changed since the last check?
                              no  ──► finish
                              yes ──► run `mvn -q -B test`  (or `./gradlew --console=plain test`)
                                        green ──► finish
                                        red   ──► block, send Claude the trimmed failure
                                                  (3 blocks max, then it lets go and warns you)
```

It compares a checksum of your Java, build and resource files with the last state it checked, so it only builds when they changed. The first time Claude finishes in a project there is nothing to compare with, so it builds once. If the project's tests already fail at that point, the gate blocks Claude up to 3 times before letting go, even if you only asked a question. A build that times out, a missing build tool or a missing `jq` never blocks Claude; you just get a warning.

## The subagents

Ask for them by name, or let Claude pick them up from the `CLAUDE.md` block.

| Subagent | Use it for | Example prompt |
|---|---|---|
| `java-reviewer` | Review of the uncommitted diff: bugs, resource leaks, security, missing tests. Verdict `BLOCK`, `FIX` or `OK`, then findings with `file:line`. No praise, no padding. | *Use java-reviewer on my uncommitted changes.* |
| `java-test-writer` | JUnit 5, Mockito and AssertJ tests in your project's own style. Can edit test sources only (a hook enforces it). | *Use java-test-writer to cover OrderService, including refund edge cases.* |
| `java-upgrader` | Java 8/11/17 to 17/21+: build and plugin upgrades first, then records, switch expressions, text blocks and so on, one verified step at a time. Knows the behaviour traps (`Stream.toList()` is unmodifiable, `List.of` rejects nulls). | *Use java-upgrader to move this project to Java 21.* |
| `java-concurrency-auditor` | Races, deadlocks, executor and `CompletableFuture` misuse, virtual-thread pinning. Every finding comes with a concrete interleaving and a way to test it. | *Use java-concurrency-auditor on the cache package, I see flaky tests.* |

The agents are plain markdown in `.claude/agents/`. They inherit your model; add `model: sonnet` (or another) to the frontmatter to pin one.

## Configuration

Set variables under `env` in `.claude/settings.local.json` (personal) or `.claude/settings.json` (shared with the team):

```json
{
  "env": {
    "JAVA_KIT_GATE_MODE": "compile",
    "JAVA_KIT_BUILD_DIR": "backend"
  }
}
```

| Variable | Default | Effect |
|---|---|---|
| `JAVA_KIT_GATE` | `1` | `0` turns the build gate off. |
| `JAVA_KIT_GATE_MODE` | `test` | `compile` only compiles main and test sources (`test-compile` / `compileTestJava`). |
| `JAVA_KIT_GATE_TIMEOUT` | `480` | Seconds before a build is abandoned. The gate then warns you and lets Claude finish. |
| `JAVA_KIT_GATE_MAX_BLOCKS` | `3` | Blocked attempts allowed within 30 minutes before the gate gives up. |
| `JAVA_KIT_VERIFY_CMD` | auto | Your own build command (run with `bash -c`), for example `./mvnw -q -B -pl api -am test`. |
| `JAVA_KIT_BUILD_DIR` | auto | Sub-directory that holds the build, for monorepos. Detected automatically when there is exactly one. |
| `JAVA_KIT_SYNTAX_CHECK` | `1` | `0` turns the per-edit `javac` parse check off. |
| `JAVA_KIT_GUARD` | `1` | `0` turns the Bash guard off. |

If a variable seems to be ignored, export it in your shell before starting `claude`.

**Customizing further:** the guard's rules are a readable `case` list in `.claude/hooks/guard-bash.sh`; the allowed and denied commands are in `.claude/settings.json`; the agents and the skill are markdown.

## Why another Java kit?

There are good collections of Java skills and prompt templates for Claude Code. They tell Claude what good Java looks like. This kit adds the part they leave out: it **checks the work**. The hooks run your real build, catch syntax errors as they happen and stop dangerous commands, and the subagents are scoped (the test writer can only edit test sources, the reviewer and the auditor have no edit tools). Use it alongside a skills collection if you like.

## Limitations

Please read these.

1. **The guard is a speed bump, not a security boundary.** It reads commands lexically. `bash -c` and `eval` strings are unwrapped, but a determined or unusual command phrasing can get past it. For real isolation use Claude Code's sandbox or a container.
2. **The gate cannot tell who changed a file.** It sees every change to Java, build and resource files, whether made with Claude's edit tools, through the shell (`sed -i`, a code generator) or by you in your editor. If your own half-finished edit breaks the build, Claude is told about it.
3. **Subagent restrictions are guardrails.** `java-test-writer` has Edit and Write limited to test sources, but it also has Bash. The reviewer and the auditor have no edit tools but keep Bash for `git` commands, and are instructed not to modify anything.
4. **Slow builds.** The gate runs the build from the root (or the detected sub-directory). For large multi-module builds set `JAVA_KIT_VERIFY_CMD` to something targeted, or `JAVA_KIT_GATE_MODE=compile`.
5. **The syntax check uses your JDK's parser.** If your JDK is older than your project's language level it skips what it cannot parse. If it ever misfires, set `JAVA_KIT_SYNTAX_CHECK=0`.
6. **Platforms.** Developed and tested on Linux. The scripts are written for bash 3.2 so they should work on macOS, but no macOS test run has completed yet. CI runs the suite on Ubuntu. On Windows use WSL; Git Bash is untested.
7. **Failure summaries.** They were checked against real Gradle compile errors and real Maven plugin-resolution errors. Maven compile errors and test failures (and Gradle test failures) are covered by fixtures only so far.

## Troubleshooting

| Symptom | Fix |
|---|---|
| Nothing happens; `/hooks` shows no hooks | Accept the trust prompt, make sure `.claude/settings.json` exists in the folder you started `claude` in, and restart. `claude --debug` shows hook activity. |
| "jq is not installed" warning | Install it (`brew install jq`, `apt install jq`, `scoop install jq`). The guard and the gate stay off until you do. |
| "build gate skipped, no pom.xml or Gradle build found" | The build is in a sub-directory (or two candidates exist). Set `JAVA_KIT_BUILD_DIR`. |
| "timed out" warning | Raise `JAVA_KIT_GATE_TIMEOUT`, or use `JAVA_KIT_GATE_MODE=compile` / `JAVA_KIT_VERIFY_CMD`. |
| The gate blocked three times and then stopped | By design: after 3 failed attempts it hands control back. Run the printed command yourself. |
| Want to see what was detected | `bash .claude/hooks/java-detect.sh` |
| `$'\r': command not found` | The scripts picked up Windows line endings (a Windows `git clone` with `core.autocrlf`, or an editor that saved CRLF). The repo ships a `.gitattributes` that prevents this on a fresh clone. Re-clone inside WSL, or run `dos2unix` on the scripts. |

## Testing

```bash
bash tests/run-tests.sh
```

The suite needs only bash, `jq` and a JDK. Fake `mvn` and `gradle` scripts stand in for the build tools and fail or hang on demand. It covers the guard (about 100 command cases), the syntax check, the gate (loop guard, timeouts, monorepos, wrappers), detection and the installer (merge, idempotency, uninstall). CI runs it on Ubuntu.

## Contributing

Issues and pull requests are welcome. Keep the scripts compatible with bash 3.2 (no `mapfile`, associative arrays, `${var,,}` or GNU-only flags; the test suite lints for these), add a test for every behaviour you change, and run the suite before you push.

## License

MIT, see [LICENSE](LICENSE).
