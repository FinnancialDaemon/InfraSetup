#!/usr/bin/env bash
# The stack manifest (share/stack.manifest): component -> repository URL -> branch. Bash 3.2 compatible.
#   manifest.sh [--manifest PATH] [--dry-run] print | list | url C | branch C | check | sync LIBDIR [COMPONENT...]
#   print   the table (what setup.sh --mode C --dry-run shows)         check  every line well formed, no duplicate, the default file only names github.com/FinnancialDaemon
#   sync    clone each component's branch into LIBDIR/<Component> (an existing checkout is never overwritten: it is only checked;
#           a clean checkout on another branch is switched with `git checkout BRANCH`, a dirty one is refused). --dry-run prints the commands.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
MF="$HERE/../share/stack.manifest"; [ -f "$MF" ] || MF="$HERE/../stack.manifest"; EXPLICIT=0; DRY=0
KNOWN=" DataFeeder NewsFeeder EventHub Screener Registrar Desk Predictor Proxy Analysts "
die() { echo "manifest: $*" >&2; exit 2; }
while [ $# -gt 0 ]; do
  case "$1" in
    --manifest) [ $# -ge 2 ] || die "--manifest needs a path"; MF="$2"; EXPLICIT=1; shift ;;
    --dry-run) DRY=1 ;;
    *) break ;;
  esac
  shift
done
CMD="${1:-}"; [ $# -eq 0 ] || shift
[ -f "$MF" ] || die "manifest file not found: $MF"
rows() { sed -e 's/[[:space:]]*#.*$//' -e '/^[[:space:]]*$/d' "$MF"; }
validate() {
  local n=0 seen=" " c u b extra rc=0
  while read -r c u b extra; do
    n=$((n + 1))
    if [ -z "$c" ] || [ -z "$u" ] || [ -z "$b" ] || [ -n "$extra" ]; then echo "manifest: line '$c $u $b $extra': three fields needed (COMPONENT URL BRANCH)" >&2; rc=1; continue; fi
    case "$KNOWN" in *" $c "*) ;; *) echo "manifest: unknown component '$c' (known:$KNOWN)" >&2; rc=1 ;; esac
    case "$seen" in *" $c "*) echo "manifest: duplicate component '$c'" >&2; rc=1 ;; esac
    seen="$seen$c "
    printf '%s' "$b" | grep -qE '^[A-Za-z0-9._/+-]+$' || { echo "manifest: branch '$b' of $c has characters a branch name should not (letters, digits, . _ / + -)" >&2; rc=1; }
    case "$b" in -*) echo "manifest: branch '$b' of $c starts with a dash" >&2; rc=1 ;; esac
    if [ "$EXPLICIT" = 0 ]; then case "$u" in https://github.com/FinnancialDaemon/*) ;; *) echo "manifest: $c: the default manifest only names https://github.com/FinnancialDaemon/... (got $u); pass --manifest PATH for another source" >&2; rc=1 ;; esac; fi
  done < <(rows)
  [ "$n" -gt 0 ] || { echo "manifest: $MF has no component" >&2; rc=1; }
  return $rc
}
field() { rows | awk -v c="$1" -v f="$2" '$1 == c { print $f; found = 1 } END { exit !found }'; }
case "$CMD" in
  print) validate || exit 2; echo "stack manifest ($MF): component, repository, branch"; rows | awk '{ printf "  %-11s %-52s %s\n", $1, $2, $3 }' ;;
  list) rows | awk '{ print $1 }' ;;
  url) [ $# -ge 1 ] || die "url needs a component"; field "$1" 2 || die "no component $1 in $MF" ;;
  branch) [ $# -ge 1 ] || die "branch needs a component"; field "$1" 3 || die "no component $1 in $MF" ;;
  check) validate && echo "manifest ok: $MF" ;;
  sync)
    validate || exit 2
    [ $# -ge 1 ] || die "sync needs LIBDIR"; lib="$1"; shift
    want="$*"; rc=0
    while read -r c u b; do
      [ -z "$want" ] || case " $want " in *" $c "*) ;; *) continue ;; esac
      d="$lib/$c"
      if [ -d "$d/.git" ]; then
        cur="$(git -C "$d" rev-parse --abbrev-ref HEAD 2>/dev/null)"
        if [ "$cur" = "$b" ]; then echo "$c: already at $d on $b (kept)"; continue; fi
        if [ "$DRY" = 1 ]; then echo "+ git -C $d checkout $b   ($c is on '$cur')"; continue; fi
        if [ -n "$(git -C "$d" status --porcelain 2>/dev/null)" ]; then echo "manifest: $d is on '$cur' with uncommitted changes: not switched to $b; commit or stash it, or edit the manifest" >&2; rc=1; continue; fi
        echo "+ git -C $d fetch origin $b"; git -C "$d" fetch -q origin "$b" || { echo "manifest: could not fetch $b for $c" >&2; rc=1; continue; }
        echo "+ git -C $d checkout $b"; git -C "$d" checkout -q "$b" || { echo "manifest: could not check out $b in $d" >&2; rc=1; }
      elif [ -e "$d" ]; then echo "manifest: $d exists but is not a git checkout: move it" >&2; rc=1
      else
        echo "+ git clone --branch $b $u $d"
        [ "$DRY" = 1 ] && continue
        mkdir -p "$lib" && git clone -q --branch "$b" "$u" "$d" || { echo "manifest: could not clone $u (branch $b); a private repository needs 'gh auth login' or an SSH key first" >&2; rc=1; }
      fi
    done < <(rows)
    exit $rc ;;
  *) die "usage: manifest.sh [--manifest PATH] [--dry-run] print|list|url C|branch C|check|sync LIBDIR [C...]" ;;
esac
