#!/bin/zsh
set -euo pipefail

fixture="/tmp/HiraReleaseAcceptance"
action="${1:-create}"

case "$action" in
  create)
    [[ ! -e "$fixture" ]] || { echo "Fixture already exists: $fixture"; exit 1; }
    mkdir -p "$fixture"
    source_one="$fixture/.wiring-v1.txt"
    source_two="$fixture/.wiring-v2.txt"
    print -r -- 'Hira disposable wiring document version 1' > "$source_one"
    print -r -- 'Hira disposable wiring document version 2' > "$source_two"
    /usr/sbin/cupsfilter -m application/pdf "$source_one" > "$fixture/wiring-v1.pdf" 2>/dev/null
    /usr/sbin/cupsfilter -m application/pdf "$source_two" > "$fixture/wiring-v2.pdf" 2>/dev/null
    print -r -- 'Hira v1.2 disposable release acceptance notes.' > "$fixture/notes.txt"
    print -r -- 'Disposable multi-app acceptance document.' > "$fixture/sample.txt"
    /usr/bin/trash "$source_one" "$source_two"
    touch -t 202609200900 "$fixture/wiring-v1.pdf"
    touch -t 202609210900 "$fixture/wiring-v2.pdf"
    ;;
  clean)
    [[ "$fixture" == "/tmp/HiraReleaseAcceptance" ]] || exit 1
    if [[ -e "$fixture" ]]; then /usr/bin/trash "$fixture"; fi
    ;;
  *)
    echo "Usage: $0 [create|clean]"
    exit 2
    ;;
esac
