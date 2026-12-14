#!/usr/bin/env bash
# Offline math-lane runner: compiles the pure focal-zoom model plus its JVM
# tests with the cached Kotlin compiler and runs them against cached JUnit,
# then builds and runs the Swift probe. No Gradle, no network, no device.
set -euo pipefail
dir=$(cd "$(dirname "$0")" && pwd)
GUH="${GRADLE_USER_HOME:-$HOME/.gradle/caches/modules-2}"

COMPILER="$GUH/files-2.1/org.jetbrains.kotlin/kotlin-compiler-embeddable/2.2.21/b13aed5cf8412f9ee9d1e4db21bdcfebcc24f606/kotlin-compiler-embeddable-2.2.21.jar"
STDLIB="$GUH/files-2.1/org.jetbrains.kotlin/kotlin-stdlib/2.2.21/fa374a986e128314c3db00a20aae55f72a258511/kotlin-stdlib-2.2.21.jar"
JUNIT="$GUH/files-2.1/junit/junit/4.13.2/8ac9e16d933b6fb43bc7f576336b8f4d7eb5ba12/junit-4.13.2.jar"
HAMCREST="$GUH/files-2.1/org.hamcrest/hamcrest-core/1.3/42a25dc3219429f0e5d060061f71acb49bf010a0/hamcrest-core-1.3.jar"

REFLECT="$GUH/files-2.1/org.jetbrains.kotlin/kotlin-reflect/2.2.10/98d0ca9819d98cb3aa5c0a25793830b6659feee2/kotlin-reflect-2.2.10.jar"

COROUTINES="$GUH/files-2.1/org.jetbrains.kotlinx/kotlinx-coroutines-core-jvm/1.10.2/4a9f78ef49483748e2c129f3d124b8fa249dafbf/kotlinx-coroutines-core-jvm-1.10.2.jar"

ANNOT="$GUH/files-2.1/org.jetbrains/annotations/13.0/919f0dfe192fb4e063e7dacadee7f8bb9a2672a9/annotations-13.0.jar"

for jar in "$COMPILER" "$STDLIB" "$REFLECT" "$COROUTINES" "$ANNOT" "$JUNIT" "$HAMCREST"; do
  if [ ! -f "$jar" ]; then echo "missing cached jar: $jar" >&2; exit 1; fi
done

out=$(mktemp -d "${TMPDIR:-/tmp}/focal-XXXXXXXX")
trap 'rm -rf "$out"' EXIT

echo "== kotlinc: K2JVMCompiler 2.2.21 (cached, offline) =="
java -cp "$COMPILER:$STDLIB:$REFLECT:$COROUTINES:$ANNOT" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler \
  -no-stdlib -no-reflect -jvm-target 17 \
  -classpath "$STDLIB:$JUNIT:$HAMCREST" \
  -d "$out/classes" \
  "$dir/MirrorFocalZoom.kt" "$dir/MirrorFocalZoomTest.kt"

echo "== junit 4.13.2 + hamcrest 1.3 (cached, offline) =="
java -cp "$out/classes:$STDLIB:$JUNIT:$HAMCREST" \
  org.junit.runner.JUnitCore expo.modules.appsharemirror.MirrorFocalZoomTest

echo "== swiftc $(swiftc --version 2>&1 | head -1) =="
swiftc "$dir/MirrorFocalZoom.swift" "$dir/MirrorFocalZoomProbe.swift" -o "$out/probe"
"$out/probe"
