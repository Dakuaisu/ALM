#!/bin/sh
# Hosted integration is deliberately blocked until all listed isolation requirements exist.
# Do not source credentials, invoke local CI, or open a network connection from this gate.
set -eu
set +x

printf '%s\n' \
  'BLOCKED: the full hosted integration suite has no isolated fixture harness.' \
  'docs/RESULTS.md (Release gate and hosted test project) records the prior manual 33-migration and pgTAP run plus the synthetic REST smoke.' \
  'The manual write-run commands were not retained; scripts/hosted_check.sh is readiness-only.' \
  'Migrations include schema-wide privilege changes affecting unrelated public objects.' \
  'Existing conformance and REST fixtures reset shared public tables.' \
  'A scoped migration strategy and isolated, cleanable hosted fixtures are required.' >&2
exit 1
