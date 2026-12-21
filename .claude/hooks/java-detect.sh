#!/usr/bin/env bash
# java-agent-kit: prints what the kit knows about this Java project. Read-only and safe to run
# at any time. The hooks, the subagents and the java-build skill all rely on this detection.
#
#   bash .claude/hooks/java-detect.sh

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/java-project.sh
. "$HERE/lib/java-project.sh"

jk_detect
jk_commands

say() { printf '%-17s %s\n' "$1" "$2"; }

if [ "$JK_BUILD" = "none" ] && [ -z "${JAVA_KIT_VERIFY_CMD:-}" ]; then
  echo "No Maven or Gradle build found in $JK_ROOT (or one or two levels below it, or the match was ambiguous)."
  echo "If the build lives in a sub-directory, set JAVA_KIT_BUILD_DIR=<sub-directory>."
  echo "Otherwise set JAVA_KIT_VERIFY_CMD='<your build and test command>'."
  exit 0
fi

# Declared Java level, read from the build files (best effort).
declared_java() {
  local v="" f tag
  if [ "$JK_BUILD" = maven ]; then
    f="$JK_DIR/pom.xml"
    for tag in maven.compiler.release maven.compiler.source java.version release source; do
      v="$(sed -n "s:.*<${tag}>[[:space:]]*\([^<[:space:]]*\)[[:space:]]*</${tag}>.*:\1:p" "$f" | head -n 1)"
      [ -n "$v" ] && break
    done
    case "$v" in
      '${'*'}')
        tag="${v#\$\{}"; tag="${tag%\}}"
        v="$(sed -n "s:.*<${tag}>[[:space:]]*\([^<[:space:]]*\)[[:space:]]*</${tag}>.*:\1:p" "$f" | head -n 1)";;
    esac
  elif [ "$JK_BUILD" = gradle ]; then
    v="$(cat "$JK_DIR"/build.gradle "$JK_DIR"/build.gradle.kts 2>/dev/null | sed -n \
      -e 's/.*JavaLanguageVersion\.of(\([0-9][0-9]*\)).*/\1/p' \
      -e "s/.*[Cc]ompatibility[[:space:]]*=[[:space:]]*['\"]\{0,1\}\(1\.\)\{0,1\}\([0-9][0-9]*\)['\"]\{0,1\}.*/\2/p" \
      -e 's/.*VERSION_\(1_\)\{0,1\}\([0-9][0-9]*\).*/\2/p' \
      -e 's/.*jvmTarget[^0-9]*\(1\.\)\{0,1\}\([0-9][0-9]*\).*/\2/p' \
      | head -n 1)"
  fi
  case "$v" in 1.*) v="${v#1.}";; esac
  printf '%s' "$v"
}

# Libraries and frameworks, from every build file within three levels.
collect_build_files() {
  local f
  find "$JK_DIR" -maxdepth 3 \( -name pom.xml -o -name build.gradle -o -name build.gradle.kts -o -name libs.versions.toml \) \
    -not -path '*/node_modules/*' -not -path '*/target/*' -not -path '*/build/*' 2>/dev/null | head -n 40 \
    | while IFS= read -r f; do [ -f "$f" ] && cat "$f"; done
}
LIBTXT="$(collect_build_files)"
has() { printf '%s' "$LIBTXT" | grep -qiE "$1"; }
join_found() {   # join_found "Label:regex" ...   (labels must not contain a colon)
  local out="" item
  for item in "$@"; do
    has "${item#*:}" && out="$out, ${item%%:*}"
  done
  out="${out#, }"
  printf '%s' "${out:-none detected}"
}

TESTS="$(join_found 'JUnit 5:junit-jupiter|org\.junit\.jupiter' 'JUnit 4:<artifactId>junit</artifactId>|junit:junit[^-a-zA-Z]' 'TestNG:testng' \
  'Mockito:mockito' 'AssertJ:assertj' 'Hamcrest:hamcrest' 'Awaitility:awaitility' 'Testcontainers:testcontainers')"
STACK="$(join_found 'Spring Boot:spring-boot' 'Quarkus:quarkus' 'Micronaut:micronaut' 'Jakarta EE:jakarta\.platform|jakartaee' \
  'JPA/Hibernate:hibernate|spring-data-jpa|jakarta\.persistence' 'Lombok:lombok' 'Kotlin:kotlin-maven-plugin|org\.jetbrains\.kotlin|kotlin\("jvm"\)')"

if command -v javac >/dev/null 2>&1; then
  TOOLCHAIN="$(javac -version 2>&1 | jk_noise_filter | head -n 1)"
elif command -v java >/dev/null 2>&1; then
  TOOLCHAIN="$(java -version 2>&1 | jk_noise_filter | head -n 1)"
else
  TOOLCHAIN=""
fi
DECLARED="$(declared_java)"

say "Project root:" "$JK_ROOT"
[ "$JK_DIR" != "$JK_ROOT" ] && say "Build directory:" "$JK_DIR"
if [ "$JK_BUILD" != none ]; then
  say "Build tool:" "$JK_BUILD (wrapper: $JK_WRAPPER, command: $JK_TOOL)"
fi
say "Declared Java:" "${DECLARED:-not found in build files}"
say "Installed JDK:" "${TOOLCHAIN:-no JDK found on PATH}"
say "Test libraries:" "$TESTS"
say "Frameworks:" "$STACK"

if [ "$JK_BUILD" = maven ]; then
  MODS="$(grep -o '<module>[^<]*</module>' "$JK_DIR/pom.xml" 2>/dev/null | sed 's/<[^>]*>//g' | head -n 12 | tr '\n' ' ')"
  [ -n "$MODS" ] && say "Modules:" "$MODS"
elif [ "$JK_BUILD" = gradle ]; then
  MODS="$(grep -hE '^[[:space:]]*include' "$JK_DIR"/settings.gradle "$JK_DIR"/settings.gradle.kts 2>/dev/null | head -n 12 | tr '\n' ' ')"
  [ -n "$MODS" ] && say "Modules:" "$MODS"
fi

echo
say "Compile + tests:" "$JK_VERIFY_STR"
say "Compile only:" "$JK_COMPILE_STR"
case "$JK_BUILD" in
  maven)  say "One test:" "$JK_TOOL -q -B test -Dtest=ClassName#method   (multi-module: add -Dsurefire.failIfNoSpecifiedTests=false)";;
  gradle) say "One test:" "$JK_TOOL --console=plain test --tests 'pkg.ClassName.method'";;
esac
echo
echo "Never skip tests (-DskipTests, -x test) or add @Disabled to get to green."
exit 0
