#!/usr/bin/env sh
# Everything this package must pass: analysis, format, tests and generated code that is up to date.
set -eu
cd "$(dirname "$0")/.."
dart pub get
dart analyze
dart format --set-exit-if-changed --output=none lib/pluggie.dart lib/src/*.dart test tool example
dart test
dart run tool/generate.dart --check
