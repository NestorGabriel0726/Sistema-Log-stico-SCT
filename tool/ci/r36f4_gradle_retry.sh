#!/usr/bin/env bash
# Disposable CI only. Never emit raw dependency/build logs or command arguments.
set -euo pipefail
umask 077
if (( $# == 0 )); then exit 64; fi
log=$(mktemp)
trap 'rm -f -- "$log"' EXIT
for attempt in 1 2 3; do
  if "$@" >"$log" 2>&1; then
    printf 'PASS: Gradle command completed attempt=%s\n' "$attempt"
    exit 0
  else
    status=$?
  fi
  if grep -Eq "Could not GET 'https://(repo\.maven\.apache\.org|plugins\.gradle\.org|dl\.google\.com)/[^']*'\. Received status code 429 from server" "$log"; then
    printf 'CI_GRADLE attempt=%s classification=repository_http_429 exit=%s\n' "$attempt" "$status"
    if (( attempt == 3 )); then exit "$status"; fi
    delay=15
    if (( attempt == 2 )); then delay=45; fi
    printf 'CI_GRADLE retry_delay_seconds=%s\n' "$delay"
    sleep "$delay"
  else
    # Fixed categories only: no raw URLs, arguments, environment or log excerpts.
    category=other_failure
    if grep -Eqi 'certificate|PKIX|SSLHandshakeException' "$log"; then
      category=tls_or_certificate_failure
    elif grep -Eqi 'Could not resolve|Could not GET' "$log"; then
      category=dependency_resolution_failure
    elif grep -Eqi 'Compilation failed|Compilation error|Error: |BUILD FAILED' "$log"; then
      category=build_failure
    fi
    printf 'CI_GRADLE attempt=%s classification=%s exit=%s\n' "$attempt" "$category" "$status"
    # Only fixed labels from trusted patterns, never captured task names,
    # paths, error text, resource values, credentials or command arguments.
    # Multiple labels may apply; do not retry non-429 failures.
    for phase in lint r8 kotlin java dart resources manifest packaging signing; do
      case "$phase" in
        lint) pattern="Execution failed for task '[^']*:(lintVital[^']*|lintAnalyze[^']*|lintReport[^']*|lint[^']*)'|Lint found fatal errors" ;;
        r8) pattern="Execution failed for task '[^']*:(minify[^']*WithR8|shrink[^']*)'|ERROR: R8:|Missing classes detected while running R8" ;;
        kotlin) pattern="Execution failed for task '[^']*:compile[^']*Kotlin'|Kotlin compiler compilation error" ;;
        java) pattern="Execution failed for task '[^']*:compile[^']*JavaWithJavac'" ;;
        dart) pattern="Execution failed for task '[^']*:compileFlutterBuild[^']*'|Target kernel_snapshot_program failed" ;;
        resources) pattern="Execution failed for task '[^']*:(merge[^']*Resources|process[^']*Resources|verify[^']*Resources)'|Android resource linking failed" ;;
        manifest) pattern="Execution failed for task '[^']*:process[^']*Manifest[^']*'|Manifest merger failed" ;;
        packaging) pattern="Execution failed for task '[^']*:(package[^']*|merge[^']*NativeLibs|strip[^']*DebugSymbols|check[^']*DuplicateClasses)'" ;;
        signing) pattern="Execution failed for task '[^']*:(validateSigning[^']*|sign[^']*)'" ;;
      esac
      if grep -Eqi "$pattern" "$log"; then
        printf 'CI_GRADLE_FAILURE phase=%s\n' "$phase"
      fi
    done
    # Task and exception labels are also fixed; do not print raw stack traces.
    for task in jni_lint_vital_analyze app_lint_vital_analyze firebase_core_lint firebase_messaging_lint lint_worker; do
      case "$task" in
        jni_lint_vital_analyze) pattern="Execution failed for task ':jni:lintVitalAnalyzeRelease'" ;;
        app_lint_vital_analyze) pattern="Execution failed for task ':app:lintVitalAnalyzeRelease'" ;;
        firebase_core_lint) pattern="Execution failed for task ':firebase_core:lint[^']*'" ;;
        firebase_messaging_lint) pattern="Execution failed for task ':firebase_messaging:lint[^']*'" ;;
        lint_worker) pattern='AndroidLintWorkAction|LintWorkAction|AndroidLintTask' ;;
      esac
      if grep -Eqi "$pattern" "$log"; then
        printf 'CI_GRADLE_FAILURE task=%s\n' "$task"
      fi
    done
    for reason in heap metaspace daemon missing_classes lint_fatal disk dependency tls class_not_found class_definition missing_method class_cast illegal_access linkage initialization unsupported_class_version lint_internal worker_failure native_memory; do
      case "$reason" in
        heap) pattern='Java heap space|GC overhead limit exceeded|OutOfMemoryError: Java heap' ;;
        metaspace) pattern='OutOfMemoryError: Metaspace|exhausted JVM metaspace' ;;
        daemon) pattern='Gradle build daemon disappeared unexpectedly|daemon has disappeared|daemon disappeared unexpectedly' ;;
        missing_classes) pattern='Missing classes detected while running R8|ERROR: R8: Missing class' ;;
        lint_fatal) pattern='Lint found fatal errors|Lint found errors in the project' ;;
        disk) pattern='No space left on device|Disk quota exceeded' ;;
        dependency) pattern='Could not resolve|Could not GET' ;;
        tls) pattern='PKIX|SSLHandshakeException|certificate' ;;
        class_not_found) pattern='ClassNotFoundException' ;;
        class_definition) pattern='NoClassDefFoundError' ;;
        missing_method) pattern='NoSuchMethodError|NoSuchMethodException' ;;
        class_cast) pattern='ClassCastException' ;;
        illegal_access) pattern='IllegalAccessError|IllegalAccessException|InaccessibleObjectException' ;;
        linkage) pattern='LinkageError|IncompatibleClassChangeError|NoSuchFieldError|VerifyError' ;;
        initialization) pattern='ExceptionInInitializerError|Could not initialize class' ;;
        unsupported_class_version) pattern='UnsupportedClassVersionError|Unsupported class file major version' ;;
        lint_internal) pattern='Unexpected failure during lint analysis|Lint infrastructure error|Lint crashed|Internal error in lint' ;;
        worker_failure) pattern='Failed to run Gradle Worker Daemon|Gradle Worker Daemon.*non-zero exit value|Could not start Gradle Worker Daemon' ;;
        native_memory) pattern='unable to create native thread|Native memory allocation.*failed|Cannot allocate memory' ;;
      esac
      if grep -Eqi "$pattern" "$log"; then
        printf 'CI_GRADLE_FAILURE reason=%s\n' "$reason"
      fi
    done
    exit "$status"
  fi
done
exit 1
