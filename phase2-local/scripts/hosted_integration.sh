#!/bin/sh
# Hosted integration is deliberately blocked until all listed isolation requirements exist.
# Do not source credentials, invoke local CI, or open a network connection from this gate.
set -eu
set +x

printf '%s\n' \
  'BLOCKED: hosted integration is not safe to run.' \
  'Migrations include schema-wide privilege changes affecting unrelated public objects.' \
  'Existing conformance and REST fixtures reset shared public tables.' \
  'A scoped migration strategy and isolated, cleanable hosted fixtures are required.' >&2
exit 1
