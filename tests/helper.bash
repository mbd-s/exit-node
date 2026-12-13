REPO=$(cd "$BATS_TEST_DIRNAME/.." >/dev/null && pwd)

setup_stubs() {
  STUBS=$BATS_TEST_TMPDIR/bin
  CALLS=$BATS_TEST_TMPDIR/calls
  mkdir -p "$STUBS"
  : >"$CALLS"
  export PATH=$STUBS:$PATH CALLS
  # macOS ships BSD install and stat; the scripts target GNU coreutils.
  if command -v ginstall >/dev/null; then stub install 'exec ginstall "$@"'; fi
}

stub() {
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"$STUBS/$1"
  chmod +x "$STUBS/$1"
}

file_mode() {
  if command -v gstat >/dev/null; then gstat -c %a "$1"; else stat -c %a "$1"; fi
}
