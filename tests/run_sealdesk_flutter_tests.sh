#!/usr/bin/env bash
set -euo pipefail

repository=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
flutter_executable=${FLUTTER:-flutter}

# The TailDesk tests now import the native bridge and shared application widgets.
cd "$repository/flutter"
"$flutter_executable" --suppress-analytics pub get
"$flutter_executable" --suppress-analytics analyze --no-pub --no-fatal-warnings --no-fatal-infos
"$flutter_executable" --suppress-analytics test --no-pub --reporter expanded --timeout 60s test/taildesk_*_test.dart
