#!/bin/bash
# Testy instalátoru v simulovaném Termux prostředí.
# Falešné HOME/PREFIX, mockované pkg/curl/proot-distro a falešný oficiální
# instalátor. Skutečné zařízení to nenahradí, ale chytí regrese v logice.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
FIXTURES="$TMP/fixtures"
mkdir -p "$FIXTURES"
if [ "${KEEP_TEST_TMP:-0}" = "1" ]; then
  echo "Testovací adresář: $TMP"
else
  trap 'rm -rf "$TMP"' EXIT
fi

PASS=0
FAIL=0
ok()   { PASS=$((PASS + 1)); echo "  ok   $*"; }
bad()  { FAIL=$((FAIL + 1)); echo "  FAIL $*"; }
assert_eq()       { [ "$1" = "$2" ] && ok "$3" || bad "$3 (čekal jsem '$2', dostal '$1')"; }
assert_contains() { grep -qF -- "$2" "$1" 2>/dev/null && ok "$3" || bad "$3 (v $1 chybí '$2')"; }
assert_not_contains() { grep -qF -- "$2" "$1" 2>/dev/null && bad "$3 (v $1 je navíc '$2')" || ok "$3"; }
assert_exists()   { [ -e "$1" ] && ok "$2" || bad "$2 (chybí $1)"; }
assert_absent()   { [ -e "$1" ] && bad "$2 (existuje $1)" || ok "$2"; }

# --- fixtures ---------------------------------------------------------------

cat > "$FIXTURES/official-install.sh" <<'EOF'
#!/bin/bash
# Falešný oficiální instalátor: vytvoří falešné agy a (jako ten pravý
# přes `agy install`) si sáhne do .bashrc.
dir=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dir) dir="$2"; shift 2 ;;
    *) shift ;;
  esac
done
mkdir -p "$dir"
cat > "$dir/agy" <<EOS
#!/bin/bash
if [ "\${1:-}" = "--version" ]; then
  [ "${MOCK_AGY_BROKEN:-0}" = "1" ] && exit 1
  echo "${MOCK_AGY_VERSION:-9.9.9}"
  exit 0
fi
printf 'agy-args:'
for a in "\$@"; do printf ' [%s]' "\$a"; done
echo
echo "TMPDIR=\${TMPDIR:-} BROWSER=\${BROWSER:-} SSL=\${SSL_CERT_FILE:-}"
EOS
chmod +x "$dir/agy"
echo "# official-installer-junk" >> "$HOME/.bashrc"
exit 0
EOF

cat > "$FIXTURES/proot-distro" <<'EOF'
#!/bin/bash
# Falešné proot-distro: distros jsou adresáře, guest agy je soubor.
state="${MOCK_STATE:?}/distros"
mkdir -p "$state"
echo "proot-distro $*" >> "$MOCK_STATE/proot.log"
cmd="${1:-}"; shift || true
case "$cmd" in
  install)
    mkdir -p "$state/$1"; echo "installed $1"; exit 0 ;;
  remove)
    rm -rf "$state/$1"; echo "removed $1"; exit 0 ;;
  login)
    distro=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --bind|--work-dir|--user|--env) shift 2 ;;
        --) shift; break ;;
        *) distro="$1"; shift ;;
      esac
    done
    [ -d "$state/$distro" ] || { echo "distro $distro not installed" >&2; exit 1; }
    # zbytek je příkaz v guestu
    case "${1:-}" in
      /bin/true) exit 0 ;;
      /bin/bash)
        printf '%s' "${3:-}" > "$MOCK_STATE/guest-script.sh"
        # guest instalace: vytvoříme falešné guest agy, verze jako poslední řádek
        echo "${MOCK_AGY_VERSION:-9.9.9}" > "$MOCK_STATE/guest-agy-version"
        echo "apt-get update (mock)"
        echo "${MOCK_AGY_VERSION:-9.9.9}"
        exit 0 ;;
      /bin/sh)
        rm -f "$MOCK_STATE/guest-agy-version"
        exit 0 ;;
      /usr/bin/env)
        shift
        while [ "$#" -gt 0 ]; do
          case "$1" in *=*) shift ;; *) break ;; esac
        done
        shift # cesta k guest agy
        [ -f "$MOCK_STATE/guest-agy-version" ] || exit 127
        if [ "${1:-}" = "--version" ]; then
          cat "$MOCK_STATE/guest-agy-version"; exit 0
        fi
        printf 'guest-agy-args:'
        for a in "$@"; do printf ' [%s]' "$a"; done
        echo
        exit 0 ;;
      *) echo "mock proot-distro: neznámý guest příkaz ${1:-}" >&2; exit 1 ;;
    esac
    ;;
  *) echo "mock proot-distro: neznámý příkaz $cmd" >&2; exit 1 ;;
esac
EOF
chmod +x "$FIXTURES/official-install.sh" "$FIXTURES/proot-distro"

setup_case() {
  local name="$1"
  T_HOME="$TMP/$name/home"
  T_PREFIX="$TMP/$name/prefix"
  T_MOCKBIN="$TMP/$name/mockbin"
  T_STATE="$TMP/$name/state"
  mkdir -p "$T_HOME" "$T_PREFIX/bin" "$T_PREFIX/etc/tls" "$T_PREFIX/tmp" \
           "$T_MOCKBIN" "$T_STATE"
  echo "fake-ca" > "$T_PREFIX/etc/tls/cert.pem"
  echo "nameserver 8.8.8.8" > "$T_PREFIX/etc/resolv.conf"

  cat > "$T_MOCKBIN/pkg" <<EOF
#!/bin/bash
echo "pkg \$*" >> "$T_STATE/pkg.log"
if [ "\${1:-}" = "install" ]; then
  shift
  for p in "\$@"; do
    case "\$p" in
      proot-distro)
        cp "$FIXTURES/proot-distro" "$T_MOCKBIN/proot-distro"
        chmod +x "$T_MOCKBIN/proot-distro" ;;
    esac
  done
fi
exit 0
EOF

  cat > "$T_MOCKBIN/curl" <<'EOF'
#!/bin/bash
[ "${MOCK_CURL_FAIL:-0}" = "1" ] && exit 22
dest=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) dest="$2"; shift 2 ;;
    *) shift ;;
  esac
done
cp "$MOCK_FIXTURES/official-install.sh" "$dest"
EOF

  for stub in git rg termux-open-url; do
    printf '#!/bin/bash\nexit 0\n' > "$T_MOCKBIN/$stub"
  done
  chmod +x "$T_MOCKBIN"/*

  export HOME="$T_HOME" PREFIX="$T_PREFIX" TMPDIR="$T_PREFIX/tmp"
  export PATH="$T_MOCKBIN:$T_HOME/.local/bin:/usr/bin:/bin"
  export AGY_TERMUX_ALLOW_NON_TERMUX=1 AGY_TERMUX_ARCH=aarch64
  export SHELL=/bin/bash MOCK_STATE="$T_STATE" MOCK_FIXTURES="$FIXTURES"
  export MOCK_AGY_VERSION=9.9.9
  unset MOCK_AGY_BROKEN MOCK_CURL_FAIL SSL_CERT_FILE BROWSER
}

# --- 1. dry-run nic nemění ----------------------------------------------------

echo "== dry-run =="
setup_case dryrun
out="$(bash "$ROOT/install.sh" --dry-run 2>&1)"; status=$?
assert_eq "$status" "0" "dry-run skončí úspěšně"
case "$out" in *"Dry-run"*) ok "dry-run vypíše plán" ;; *) bad "dry-run vypíše plán" ;; esac
assert_absent "$T_HOME/.local/bin/agy" "dry-run nevytvoří wrapper"

# --- 2. nativní instalace, záloha cizího agy, aktualizace ---------------------

echo "== nativní instalace =="
setup_case native
mkdir -p "$T_HOME/.local/bin"
printf '#!/bin/bash\necho cizi-agy\n' > "$T_HOME/.local/bin/agy"
chmod +x "$T_HOME/.local/bin/agy"
echo "export FOO=1" > "$T_HOME/.bashrc"

bash "$ROOT/install.sh" --yes > "$T_STATE/install.log" 2>&1; status=$?
assert_eq "$status" "0" "nativní instalace projde"
assert_contains "$T_HOME/.local/bin/agy" "antigravity-cli-termux-managed" "wrapper je náš"
backup="$(ls "$T_HOME"/.local/bin/agy.pre-antigravity-termux.* 2>/dev/null | head -n 1)"
assert_contains "$backup" "cizi-agy" "cizí agy je zálohované, ne smazané"
assert_eq "$(bash "$T_HOME/.local/bin/agy" --version)" "9.9.9" "wrapper vrací verzi"
args_out="$(bash "$T_HOME/.local/bin/agy" --echo "a b")"
case "$args_out" in *"[a b]"*) ok "argumenty s mezerou projdou beze změny" ;; *) bad "argumenty s mezerou ($args_out)" ;; esac
case "$args_out" in *"BROWSER=termux-open-url"*) ok "wrapper nastaví BROWSER pro OAuth" ;; *) bad "wrapper nastaví BROWSER ($args_out)" ;; esac
case "$args_out" in *"SSL=$T_PREFIX/etc/tls/cert.pem"*) ok "wrapper nastaví SSL_CERT_FILE" ;; *) bad "wrapper nastaví SSL_CERT_FILE ($args_out)" ;; esac
assert_contains "$T_HOME/.bashrc" "export FOO=1" "původní .bashrc zůstal"
assert_not_contains "$T_HOME/.bashrc" "official-installer-junk" "změny oficiálního instalátoru v rc jsou vrácené"
assert_eq "$(grep -c 'antigravity-cli-termux >>>' "$T_HOME/.bashrc")" "1" "PATH blok je v .bashrc jednou"

export MOCK_AGY_VERSION=9.9.10
bash "$ROOT/install.sh" --yes > "$T_STATE/update.log" 2>&1; status=$?
assert_eq "$status" "0" "aktualizace projde"
assert_eq "$(bash "$T_HOME/.local/bin/agy" --version)" "9.9.10" "po aktualizaci běží nová verze"
assert_eq "$(grep -c 'antigravity-cli-termux >>>' "$T_HOME/.bashrc")" "1" "PATH blok se při aktualizaci neduplikuje"

bash "$T_HOME/.local/bin/agy-termux" status > "$T_STATE/status.log" 2>&1
assert_contains "$T_STATE/status.log" "native" "status hlásí nativní režim"
bash "$T_HOME/.local/bin/agy-termux" doctor > "$T_STATE/doctor.log" 2>&1; status=$?
assert_eq "$status" "0" "doctor je spokojený"

# --- 3. rozbitá aktualizace = rollback ----------------------------------------

echo "== rollback =="
export MOCK_AGY_VERSION=9.9.11 MOCK_AGY_BROKEN=1
bash "$ROOT/install.sh" --mode native --yes > "$T_STATE/broken.log" 2>&1; status=$?
[ "$status" != "0" ] && ok "rozbitá aktualizace selže" || bad "rozbitá aktualizace selže"
unset MOCK_AGY_BROKEN
assert_eq "$(bash "$T_HOME/.local/bin/agy" --version)" "9.9.10" "po rollbacku běží předchozí verze"

# --- 4. odinstalace s purge ----------------------------------------------------

echo "== odinstalace (purge) =="
mkdir -p "$T_HOME/.gemini/antigravity-cli"
echo '{}' > "$T_HOME/.gemini/antigravity-cli/settings.json"
bash "$T_HOME/.local/bin/agy-termux" uninstall --yes --purge > "$T_STATE/uninstall.log" 2>&1; status=$?
assert_eq "$status" "0" "odinstalace projde"
assert_absent "$T_HOME/.local/bin/agy" "wrapper je pryč"
assert_absent "$T_HOME/.local/bin/agy-termux" "správce je pryč"
assert_absent "$T_HOME/.gemini/antigravity-cli" "purge smaže přihlášení"
assert_not_contains "$T_HOME/.bashrc" "antigravity-cli-termux" "PATH blok je pryč z .bashrc"
assert_contains "$T_HOME/.bashrc" "export FOO=1" "zbytek .bashrc zůstal"

# --- 5. auto režim: nativní selže, PRoot fallback ------------------------------

echo "== PRoot fallback =="
setup_case proot
export MOCK_AGY_BROKEN=1
bash "$ROOT/install.sh" --yes > "$T_STATE/install.log" 2>&1; status=$?
assert_eq "$status" "0" "auto režim s fallbackem projde"
assert_contains "$T_HOME/.local/share/antigravity-termux/state" "mode=proot" "stav hlásí PRoot režim"
assert_contains "$T_HOME/.local/share/antigravity-termux/state" "created_distro=1" "instalátor si pamatuje vytvořené distro"
assert_contains "$T_STATE/pkg.log" "proot-distro" "proot-distro se doinstalovalo přes pkg"
unset MOCK_AGY_BROKEN
assert_eq "$(bash "$T_HOME/.local/bin/agy" --version)" "9.9.9" "wrapper přes PRoot vrací verzi"
assert_contains "$T_STATE/proot.log" "--bind $T_HOME:$T_HOME" "Termux HOME se bind-mountuje na stejnou cestu"
bash -n "$T_STATE/guest-script.sh" && ok "guest instalační skript má platnou syntaxi" || bad "guest instalační skript má platnou syntaxi"
assert_contains "$T_STATE/guest-script.sh" "termux-open-url" "guest skript vytváří xdg-open bridge"

mkdir -p "$T_HOME/.gemini/antigravity-cli"
echo '{}' > "$T_HOME/.gemini/antigravity-cli/settings.json"
bash "$T_HOME/.local/bin/agy-termux" uninstall --yes --remove-distro > "$T_STATE/uninstall.log" 2>&1; status=$?
assert_eq "$status" "0" "PRoot odinstalace projde"
assert_absent "$T_STATE/distros/ubuntu" "vytvořené distro je odstraněné"
assert_exists "$T_HOME/.gemini/antigravity-cli/settings.json" "bez --purge přihlášení zůstává"

# --- 6. samostatný uninstall.sh -------------------------------------------------

echo "== uninstall.sh bez správce =="
setup_case standalone
bash "$ROOT/install.sh" --yes > /dev/null 2>&1
rm -f "$T_HOME/.local/bin/agy-termux"
bash "$ROOT/uninstall.sh" --yes > "$T_STATE/uninstall.log" 2>&1; status=$?
assert_eq "$status" "0" "samostatný uninstall.sh projde"
assert_absent "$T_HOME/.local/bin/agy" "wrapper je pryč i bez správce"

# --- 7. wake-lock a fish ---------------------------------------------------------

echo "== wake-lock a fish =="
setup_case wakelock
bash "$ROOT/install.sh" --yes --wake-lock > /dev/null 2>&1
assert_contains "$T_HOME/.config/antigravity-termux/config" "wake_lock=1" "wake-lock se uloží do konfigurace"
for stub in termux-wake-lock termux-wake-unlock; do
  printf '#!/bin/bash\necho %s >> "%s/wake.log"\n' "$stub" "$T_STATE" > "$T_MOCKBIN/$stub"
  chmod +x "$T_MOCKBIN/$stub"
done
bash "$T_HOME/.local/bin/agy" --version > /dev/null 2>&1
assert_contains "$T_STATE/wake.log" "termux-wake-lock" "wrapper wake-lock získá"
assert_contains "$T_STATE/wake.log" "termux-wake-unlock" "wrapper wake-lock uvolní"

setup_case fish
export SHELL=/usr/bin/fish
bash "$ROOT/install.sh" --yes > /dev/null 2>&1; status=$?
assert_eq "$status" "0" "instalace s fish shellem projde"
assert_contains "$T_HOME/.config/fish/config.fish" "fish_add_path" "fish dostane fish_add_path blok"

# --- 8. syntaxe ------------------------------------------------------------------

echo "== syntaxe =="
for f in install.sh uninstall.sh tests/run-tests.sh; do
  bash -n "$ROOT/$f" && ok "bash -n $f" || bad "bash -n $f"
done
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck -S warning "$ROOT/install.sh" "$ROOT/uninstall.sh" \
    && ok "shellcheck" || bad "shellcheck"
else
  echo "  info shellcheck není k dispozici, přeskočeno"
fi

echo
echo "Výsledek: $PASS ok, $FAIL chyb"
[ "$FAIL" = "0" ]
