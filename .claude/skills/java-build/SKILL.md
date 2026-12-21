---
name: java-build
description: Detect a Java project's build tool (Maven or Gradle, wrapper or not), declared Java version, test libraries and the exact compile, test and single-test commands before building, testing or changing Java code. Use at the start of any Java task and whenever you are unsure how to run the build.
---

# Java build detection

Do not guess how this project builds. Detect it.

1. Run:

   ```bash
   bash .claude/hooks/java-detect.sh
   ```

2. Use the commands it prints, verbatim:
   - **Compile + tests**: run this to verify a change.
   - **Compile only**: a faster check while iterating.
   - **One test**: run the test you just wrote or changed before running the whole suite.

3. Match the project:
   - Use the **declared Java version**, not the installed JDK, to decide which language features and APIs are allowed.
   - Use the **test libraries** it lists. Do not introduce a second assertion or mocking library.
   - Prefer the wrapper (`./mvnw`, `./gradlew`) when it says one exists.

4. If it reports no build found, the build is probably in a sub-directory. Ask the user for the directory, or tell them to set `JAVA_KIT_BUILD_DIR` (a sub-directory of the project) or `JAVA_KIT_VERIFY_CMD` (their own build command) in `.claude/settings.local.json` under `env`.

## Rules

- Never use `-DskipTests`, `-Dmaven.test.skip=true`, `-x test` or `@Disabled` to get to green. A red test is information: fix the code, or report that the failure was there before your change.
- Never run `deploy`, `release`, `publish` or signing goals. Releases are a human decision.
- After editing Java or build files, a hook runs the full build when you finish and sends you the failures. Run the relevant tests yourself first, so that the hook finds nothing.
