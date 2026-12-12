#!/data/data/com.termux/files/usr/bin/bash
# antigravity-cli-termux installer
# Nainstaluje oficiální Google Antigravity CLI (agy) pro Termux.
#
# Výchozí režim "auto" nejdřív zkusí oficiální nativní Android/Bionic build.
# Teprve když nativní binárka na zařízení neběží, nabídne záložní režim
# přes proot-distro (Ubuntu/glibc). Žádná binárka se nepatchuje a žádný
# cizí předpatchovaný build se nestahuje.
set -Eeuo pipefail

OFFICIAL_INSTALL_URL="${AGY_OFFICIAL_INSTALL_URL:-https://antigravity.google/cli/install.sh}"
PREFIX_DIR="${AGY_TERMUX_PREFIX:-${PREFIX:-/data/data/com.termux/files/usr}}"
HOME_DIR="${HOME:?HOME není nastavené}"
BIN_DIR="$HOME_DIR/.local/bin"
LIB_DIR="$HOME_DIR/.local/lib/antigravity-cli"
REAL_BIN="$LIB_DIR/agy"
WRAPPER="$BIN_DIR/agy"
MANAGER="$BIN_DIR/agy-termux"
STATE_DIR="$HOME_DIR/.local/share/antigravity-termux"
CONFIG_DIR="$HOME_DIR/.config/antigravity-termux"
STATE_FILE="$STATE_DIR/state"
CONFIG_FILE="$CONFIG_DIR/config"
MARKER="antigravity-cli-termux-managed"
RC_BEGIN="# >>> antigravity-cli-termux >>>"
RC_END="# <<< antigravity-cli-termux <<<"

MODE="auto"
DISTRO="ubuntu"
ASSUME_YES=0
DRY_RUN=0
MINIMAL=0
NO_PKG_UPDATE=0
NO_SHELL_RC=0
SETUP_STORAGE=0
WITH_TERMUX_API=0
FALLBACK_PROOT=""        # "", "yes", "no"
OPT_WAKE_LOCK=""
OPT_DISABLE_AUTO_UPDATE=""
OPT_HIDE_LOGO=""
CREATED_DISTRO=0
INSTALLED_VERSION=""

log()  { printf '%s\n' "$*"; }
warn() { printf 'Varování: %s\n' "$*" >&2; }
die()  { printf 'Chyba: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Použití: bash install.sh [volby]

Režimy:
  --mode auto|native|proot   auto (výchozí): nativní Android build,
                              při selhání nabídne PRoot fallback
  --distro JMENO             distro pro PRoot režim (výchozí: ubuntu)
  --fallback-proot           při selhání nativního režimu rovnou použít PRoot
  --no-fallback              PRoot fallback nikdy nenabízet

Volby:
  --yes                      nepotvrzovat dotazy (vč. stažení Ubuntu rootfs)
  --dry-run                  jen vypsat plán, nic neměnit
  --minimal                  neinstalovat doporučené nástroje (git, ripgrep)
  --no-pkg-update            nespouštět pkg update
  --no-shell-rc              neměnit .bashrc/.zshrc/config.fish
  --setup-storage            spustit termux-setup-storage (přístup k /storage)
  --with-termux-api          doinstalovat balíček termux-api
  --wake-lock                držet termux-wake-lock po dobu běhu agy
  --disable-auto-update      vypnout automatické aktualizace agy
  --hide-logo                vždy skrýt logo (úzký displej)
  -h, --help                 tato nápověda

Aktualizace: stačí instalátor spustit znovu, nebo `agy-termux update`.
Odinstalace: `agy-termux uninstall` (přihlášení a nastavení se zachovají).
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --mode) [ "$#" -ge 2 ] || die "--mode potřebuje hodnotu"; MODE="$2"; shift 2 ;;
    --mode=*) MODE="${1#--mode=}"; shift ;;
    --distro) [ "$#" -ge 2 ] || die "--distro potřebuje hodnotu"; DISTRO="$2"; shift 2 ;;
    --distro=*) DISTRO="${1#--distro=}"; shift ;;
    --yes|-y) ASSUME_YES=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --minimal) MINIMAL=1; shift ;;
    --no-pkg-update) NO_PKG_UPDATE=1; shift ;;
    --no-shell-rc) NO_SHELL_RC=1; shift ;;
    --setup-storage) SETUP_STORAGE=1; shift ;;
    --with-termux-api) WITH_TERMUX_API=1; shift ;;
    --wake-lock) OPT_WAKE_LOCK=1; shift ;;
    --disable-auto-update) OPT_DISABLE_AUTO_UPDATE=1; shift ;;
    --hide-logo) OPT_HIDE_LOGO="always"; shift ;;
    --fallback-proot) FALLBACK_PROOT="yes"; shift ;;
    --no-fallback) FALLBACK_PROOT="no"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "Neznámá volba: $1 (viz --help)" ;;
  esac
done

case "$MODE" in auto|native|proot) ;; *) die "Neplatný režim: $MODE" ;; esac
case "$DISTRO" in *[!A-Za-z0-9._-]*|"") die "Neplatný název distra: $DISTRO" ;; esac
case "$OFFICIAL_INSTALL_URL" in
  https://*) ;;
  *) [ "${AGY_TERMUX_ALLOW_NON_TERMUX:-0}" = "1" ] || die "Oficiální instalátor musí být na HTTPS adrese." ;;
esac

confirm() {
  local prompt="$1" answer=""
  [ "$ASSUME_YES" = "1" ] && return 0
  if [ -r /dev/tty ]; then
    printf '%s [y/N] ' "$prompt" > /dev/tty
    IFS= read -r answer < /dev/tty || answer=""
  else
    warn "Nelze se zeptat interaktivně. Pro pokračování přidejte --yes."
    return 1
  fi
  case "$answer" in y|Y|yes|YES|ano|ANO) return 0 ;; *) return 1 ;; esac
}

check_environment() {
  local arch os_name
  arch="${AGY_TERMUX_ARCH:-$(uname -m)}"
  case "$arch" in
    aarch64|arm64|x86_64|amd64) ;;
    *) die "Nepodporovaná architektura: $arch (agy potřebuje 64bit ARM nebo x86_64)." ;;
  esac
  if [ "${AGY_TERMUX_ALLOW_NON_TERMUX:-0}" = "1" ]; then
    return 0
  fi
  os_name="${AGY_TERMUX_OS:-$(uname -o 2>/dev/null || echo unknown)}"
  if [ ! -d "$PREFIX_DIR" ] || { [ "$os_name" != "Android" ] && ! command -v pkg >/dev/null 2>&1; }; then
    die "Tohle nevypadá jako Termux (PREFIX=$PREFIX_DIR, uname -o=$os_name). Spusťte instalátor uvnitř Termuxu z F-Droidu/GitHubu, ne z Google Play."
  fi
}

# --- balíčky ---------------------------------------------------------------

pkg_install() {
  # pkg_install balicek...
  [ "$#" -gt 0 ] || return 0
  command -v pkg >/dev/null 2>&1 || die "Chybí příkaz pkg a zároveň chybí závislosti: $*"
  if [ "$NO_PKG_UPDATE" != "1" ]; then
    log "Aktualizuji seznam balíčků (pkg update)…"
    pkg update -y || warn "pkg update selhal, zkouším instalaci i tak."
  fi
  log "Instaluji balíčky: $*"
  pkg install -y "$@"
}

ensure_host_deps() {
  local need=()
  command -v curl >/dev/null 2>&1 || need+=(curl)
  [ -f "$PREFIX_DIR/etc/tls/cert.pem" ] || need+=(ca-certificates)
  if [ "$MINIMAL" != "1" ]; then
    command -v git >/dev/null 2>&1 || need+=(git)
    command -v rg  >/dev/null 2>&1 || need+=(ripgrep)
  fi
  if [ "$WITH_TERMUX_API" = "1" ] && ! command -v termux-battery-status >/dev/null 2>&1; then
    need+=(termux-api)
  fi
  if [ "${#need[@]}" -gt 0 ]; then
    pkg_install "${need[@]}"
  fi
  command -v curl >/dev/null 2>&1 || die "curl se nepodařilo nainstalovat."
}

# --- pomocné funkce pro soubory ---------------------------------------------

is_managed() {
  [ -f "$1" ] && grep -q "$MARKER" "$1" 2>/dev/null
}

backup_foreign() {
  # Pokud na cílovém místě leží cizí soubor, neodstraňujeme ho potichu.
  local path="$1" stamp backup
  [ -e "$path" ] || [ -L "$path" ] || return 0
  is_managed "$path" && return 0
  stamp="$(date +%Y%m%d%H%M%S)"
  backup="$path.pre-antigravity-termux.$stamp"
  mv "$path" "$backup"
  warn "Původní $path jsem zálohoval jako $backup"
}

write_file_atomic() {
  # write_file_atomic cil prava  (obsah ze stdin)
  local dest="$1" perms="${2:-755}" tmp
  mkdir -p "$(dirname "$dest")"
  tmp="$dest.tmp.$$"
  cat > "$tmp"
  chmod "$perms" "$tmp"
  mv "$tmp" "$dest"
}

read_kv() {
  # read_kv soubor klic -> hodnota nebo prázdno; nic se nespouští (žádné source)
  local file="$1" key="$2" line
  [ -f "$file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      "$key="*) printf '%s' "${line#"$key="}"; return 0 ;;
    esac
  done < "$file"
}

write_config() {
  local wake hide autoupd
  wake="${OPT_WAKE_LOCK:-$(read_kv "$CONFIG_FILE" wake_lock)}";        wake="${wake:-0}"
  hide="${OPT_HIDE_LOGO:-$(read_kv "$CONFIG_FILE" hide_logo)}";        hide="${hide:-auto}"
  autoupd="${OPT_DISABLE_AUTO_UPDATE:-$(read_kv "$CONFIG_FILE" disable_auto_update)}"; autoupd="${autoupd:-0}"
  write_file_atomic "$CONFIG_FILE" 600 <<EOF
# antigravity-cli-termux – nastavení wrapperu (hodnoty čte jen wrapper)
wake_lock=$wake
hide_logo=$hide
disable_auto_update=$autoupd
EOF
}

write_state() {
  local mode="$1"
  write_file_atomic "$STATE_FILE" 600 <<EOF
mode=$mode
distro=$DISTRO
created_distro=$CREATED_DISTRO
version=$INSTALLED_VERSION
EOF
}

# --- shell integrace --------------------------------------------------------

rc_files() {
  printf '%s\n' "$HOME_DIR/.bashrc" "$HOME_DIR/.zshrc" "$HOME_DIR/.config/fish/config.fish"
}

remove_rc_block() {
  local file="$1" tmp
  [ -f "$file" ] || return 0
  grep -qF "$RC_BEGIN" "$file" || return 0
  tmp="$file.tmp.$$"
  awk -v b="$RC_BEGIN" -v e="$RC_END" '
    $0 == b { skip = 1; next }
    $0 == e { skip = 0; next }
    !skip { print }
  ' "$file" > "$tmp"
  mv "$tmp" "$file"
}

install_shell_rc() {
  [ "$NO_SHELL_RC" = "1" ] && return 0
  local shell_name file
  shell_name="$(basename "${SHELL:-bash}")"
  case "$shell_name" in
    fish) file="$HOME_DIR/.config/fish/config.fish" ;;
    zsh)  file="$HOME_DIR/.zshrc" ;;
    *)    file="$HOME_DIR/.bashrc" ;;
  esac
  mkdir -p "$(dirname "$file")"
  touch "$file"
  remove_rc_block "$file"
  {
    printf '%s\n' "$RC_BEGIN"
    if [ "$shell_name" = "fish" ]; then
      printf 'fish_add_path %s\n' "$BIN_DIR"
    else
      printf 'export PATH="%s:$PATH"\n' "$BIN_DIR"
    fi
    printf '%s\n' "$RC_END"
  } >> "$file"
  log "PATH jsem nastavil v $file (nový shell, nebo: hash -r)."
}

# Oficiální instalátor spouští `agy install`, který si sám upravuje shell
# konfiguraci. My si PATH spravujeme vlastním označeným blokem, proto rc
# soubory kolem oficiální instalace zálohujeme a vrátíme do původního stavu.
RC_BACKUP_DIR=""
snapshot_rc() {
  RC_BACKUP_DIR="$(mktemp -d "${TMPDIR:-$PREFIX_DIR/tmp}/agy-rc.XXXXXX")"
  local i=0 file
  while IFS= read -r file; do
    i=$((i + 1))
    if [ -f "$file" ]; then cp -p "$file" "$RC_BACKUP_DIR/$i"; else : > "$RC_BACKUP_DIR/$i.absent"; fi
  done <<EOF
$(rc_files)
$HOME_DIR/.profile
EOF
}

restore_rc() {
  [ -n "$RC_BACKUP_DIR" ] || return 0
  local i=0 file
  while IFS= read -r file; do
    i=$((i + 1))
    if [ -f "$RC_BACKUP_DIR/$i.absent" ]; then
      rm -f "$file"
    elif [ -f "$RC_BACKUP_DIR/$i" ]; then
      mkdir -p "$(dirname "$file")"
      cp -p "$RC_BACKUP_DIR/$i" "$file"
    fi
  done <<EOF
$(rc_files)
$HOME_DIR/.profile
EOF
  rm -rf "$RC_BACKUP_DIR"
  RC_BACKUP_DIR=""
}

# --- wrapper a správce -------------------------------------------------------

write_wrapper() {
  backup_foreign "$WRAPPER"
  write_file_atomic "$WRAPPER" 755 <<'WRAPPER_EOF'
#!/data/data/com.termux/files/usr/bin/bash
# antigravity-cli-termux-managed – wrapper kolem oficiální binárky agy.
# Přizpůsobuje prostředí Termuxu (TMPDIR, certifikáty, prohlížeč, úzký
# displej, volitelný wake-lock) a v PRoot režimu spouští agy v Ubuntu.
set -uo pipefail

PREFIX_DIR="${AGY_TERMUX_PREFIX:-${PREFIX:-/data/data/com.termux/files/usr}}"
HOME_DIR="${HOME:?HOME není nastavené}"
BIN_DIR="$HOME_DIR/.local/bin"
REAL_BIN="$HOME_DIR/.local/lib/antigravity-cli/agy"
STATE_FILE="$HOME_DIR/.local/share/antigravity-termux/state"
CONFIG_FILE="$HOME_DIR/.config/antigravity-termux/config"

read_kv() {
  local file="$1" key="$2" line
  [ -f "$file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      "$key="*) printf '%s' "${line#"$key="}"; return 0 ;;
    esac
  done < "$file"
}

MODE="$(read_kv "$STATE_FILE" mode)";     MODE="${MODE:-native}"
DISTRO="$(read_kv "$STATE_FILE" distro)"; DISTRO="${DISTRO:-ubuntu}"
WAKE_LOCK="$(read_kv "$CONFIG_FILE" wake_lock)"
HIDE_LOGO="$(read_kv "$CONFIG_FILE" hide_logo)"
DISABLE_AUTO_UPDATE="$(read_kv "$CONFIG_FILE" disable_auto_update)"

# Termux nemá použitelné /tmp pro Android aplikace.
if [ -z "${TMPDIR:-}" ] || [ ! -w "${TMPDIR:-/nonexistent}" ]; then
  TMPDIR="$PREFIX_DIR/tmp"
  mkdir -p "$TMPDIR" 2>/dev/null || true
  export TMPDIR
fi
export TMP="${TMP:-$TMPDIR}" TEMP="${TEMP:-$TMPDIR}"

# TLS: Go binárka nemusí najít CA bundle Termuxu sama.
if [ -z "${SSL_CERT_FILE:-}" ] && [ -f "$PREFIX_DIR/etc/tls/cert.pem" ]; then
  export SSL_CERT_FILE="$PREFIX_DIR/etc/tls/cert.pem"
fi

# OAuth a odkazy mají otevřít Android prohlížeč.
if [ -z "${BROWSER:-}" ] && command -v termux-open-url >/dev/null 2>&1; then
  export BROWSER="termux-open-url"
fi

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) export PATH="$BIN_DIR:$PREFIX_DIR/bin:$PATH" ;;
esac
[ -n "${SHELL:-}" ] || export SHELL="$PREFIX_DIR/bin/bash"

# Úzký displej telefonu: logo zabírá zbytečně moc řádků.
if [ -z "${AGY_CLI_HIDE_LOGO:-}" ]; then
  case "$HIDE_LOGO" in
    always) export AGY_CLI_HIDE_LOGO=1 ;;
    never)  ;;
    *)
      cols="${COLUMNS:-}"
      [ -n "$cols" ] || cols="$(tput cols 2>/dev/null || echo 80)"
      case "$cols" in *[!0-9]*|"") cols=80 ;; esac
      [ "$cols" -lt 72 ] && export AGY_CLI_HIDE_LOGO=1
      ;;
  esac
fi

[ "$DISABLE_AUTO_UPDATE" = "1" ] && export AGY_CLI_DISABLE_AUTO_UPDATE=true

CMD=()
if [ "$MODE" = "proot" ]; then
  command -v proot-distro >/dev/null 2>&1 || {
    echo "Chyba: chybí proot-distro. Spusťte: agy-termux doctor" >&2; exit 127; }
  case "$HOME_DIR" in
    *:*)
      echo "Chyba: HOME obsahuje dvojtečku, nelze bezpečně bind-mountnout." >&2; exit 2 ;;
  esac
  work_dir="$HOME_DIR"
  case "$PWD" in
    "$HOME_DIR"|"$HOME_DIR"/*|/storage/*|/sdcard|/sdcard/*) work_dir="$PWD" ;;
  esac
  ENV_ARGS=(
    HOME=/root
    PATH=/root/.local/lib/antigravity-cli:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
    BROWSER=/usr/local/bin/xdg-open
    TMPDIR=/tmp
  )
  [ -n "${TERM:-}" ] && ENV_ARGS+=("TERM=$TERM")
  [ -n "${AGY_CLI_HIDE_LOGO:-}" ] && ENV_ARGS+=("AGY_CLI_HIDE_LOGO=$AGY_CLI_HIDE_LOGO")
  [ -n "${AGY_CLI_DISABLE_AUTO_UPDATE:-}" ] && ENV_ARGS+=("AGY_CLI_DISABLE_AUTO_UPDATE=$AGY_CLI_DISABLE_AUTO_UPDATE")
  CMD=(proot-distro login
       --bind "$HOME_DIR:$HOME_DIR"
       --work-dir "$work_dir"
       "$DISTRO" --
       /usr/bin/env "${ENV_ARGS[@]}"
       /root/.local/lib/antigravity-cli/agy "$@")
else
  [ -x "$REAL_BIN" ] || {
    echo "Chyba: oficiální binárka chybí ($REAL_BIN). Spusťte: agy-termux update" >&2; exit 127; }
  CMD=("$REAL_BIN" "$@")
fi

if [ "$WAKE_LOCK" = "1" ] && command -v termux-wake-lock >/dev/null 2>&1; then
  termux-wake-lock 2>/dev/null || true
  # Ctrl-C patří agy, ne wrapperu; wrapper jen počká a uvolní wake-lock.
  trap '' INT
  "${CMD[@]}"
  status=$?
  trap - INT
  command -v termux-wake-unlock >/dev/null 2>&1 && termux-wake-unlock 2>/dev/null || true
  exit "$status"
fi

exec "${CMD[@]}"
WRAPPER_EOF
}

write_manager() {
  backup_foreign "$MANAGER"
  write_file_atomic "$MANAGER" 755 <<'MANAGER_EOF'
#!/data/data/com.termux/files/usr/bin/bash
# antigravity-cli-termux-managed – správa instalace agy v Termuxu.
set -uo pipefail

PREFIX_DIR="${AGY_TERMUX_PREFIX:-${PREFIX:-/data/data/com.termux/files/usr}}"
HOME_DIR="${HOME:?HOME není nastavené}"
BIN_DIR="$HOME_DIR/.local/bin"
LIB_DIR="$HOME_DIR/.local/lib/antigravity-cli"
REAL_BIN="$LIB_DIR/agy"
WRAPPER="$BIN_DIR/agy"
MANAGER="$BIN_DIR/agy-termux"
STATE_DIR="$HOME_DIR/.local/share/antigravity-termux"
CONFIG_DIR="$HOME_DIR/.config/antigravity-termux"
STATE_FILE="$STATE_DIR/state"
CONFIG_FILE="$CONFIG_DIR/config"
MARKER="antigravity-cli-termux-managed"
RC_BEGIN="# >>> antigravity-cli-termux >>>"
RC_END="# <<< antigravity-cli-termux <<<"

read_kv() {
  local file="$1" key="$2" line
  [ -f "$file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      "$key="*) printf '%s' "${line#"$key="}"; return 0 ;;
    esac
  done < "$file"
}

MODE="$(read_kv "$STATE_FILE" mode)";     MODE="${MODE:-native}"
DISTRO="$(read_kv "$STATE_FILE" distro)"; DISTRO="${DISTRO:-ubuntu}"
CREATED_DISTRO="$(read_kv "$STATE_FILE" created_distro)"

version() {
  AGY_CLI_DISABLE_AUTO_UPDATE=true bash "$WRAPPER" --version 2>/dev/null | head -n 1
}

cmd_status() {
  echo "Režim:        $MODE"
  [ "$MODE" = "proot" ] && echo "Distro:       $DISTRO (vytvořil instalátor: ${CREATED_DISTRO:-0})"
  echo "Wrapper:      $WRAPPER"
  [ "$MODE" = "native" ] && echo "Binárka:      $REAL_BIN"
  echo "Verze:        $(version || echo 'nelze zjistit')"
  echo "Nastavení:    $CONFIG_FILE"
  echo "Přihlášení:   $HOME_DIR/.gemini/antigravity-cli (odinstalace ho nemaže)"
}

cmd_doctor() {
  local fail=0
  ok()   { echo "  OK   $*"; }
  bad()  { echo "  CHYBA $*"; fail=1; }
  note() { echo "  info $*"; }

  echo "Diagnostika antigravity-cli v Termuxu"
  case "$(uname -m)" in
    aarch64|arm64|x86_64|amd64) ok "architektura $(uname -m)" ;;
    *) bad "architektura $(uname -m) není podporovaná" ;;
  esac
  [ -d "$PREFIX_DIR" ] && ok "Termux PREFIX $PREFIX_DIR" || bad "PREFIX $PREFIX_DIR neexistuje"
  [ -x "$WRAPPER" ] && ok "wrapper $WRAPPER" || bad "wrapper chybí, spusťte instalátor znovu"
  case ":$PATH:" in
    *":$BIN_DIR:"*) ok "$BIN_DIR je v PATH" ;;
    *) note "$BIN_DIR není v PATH tohoto shellu (otevřete nový shell, nebo hash -r)" ;;
  esac
  [ -f "$PREFIX_DIR/etc/tls/cert.pem" ] && ok "CA certifikáty Termuxu" \
    || note "chybí CA bundle, pomůže: pkg install ca-certificates"
  [ -f "$PREFIX_DIR/etc/resolv.conf" ] && ok "resolv.conf Termuxu" \
    || note "chybí $PREFIX_DIR/etc/resolv.conf (DNS může zlobit)"
  command -v termux-open-url >/dev/null 2>&1 && ok "termux-open-url pro OAuth" \
    || note "chybí termux-open-url, OAuth odkaz budete muset kopírovat ručně"
  command -v git >/dev/null 2>&1 && ok "git" || note "git chybí (pkg install git)"
  command -v rg  >/dev/null 2>&1 && ok "ripgrep" || note "ripgrep chybí (pkg install ripgrep)"

  if [ "$MODE" = "proot" ]; then
    if command -v proot-distro >/dev/null 2>&1; then
      ok "proot-distro"
      if timeout 30 proot-distro login "$DISTRO" -- /bin/true 2>/dev/null; then
        ok "distro $DISTRO běží"
      else
        bad "distro $DISTRO se nespustilo (proot-distro login $DISTRO)"
      fi
    else
      bad "chybí proot-distro (pkg install proot-distro)"
    fi
  else
    [ -x "$REAL_BIN" ] && ok "nativní binárka $REAL_BIN" || bad "nativní binárka chybí"
  fi

  local v
  v="$(version || true)"
  [ -n "$v" ] && ok "agy --version: $v" || bad "agy --version selhalo"

  if [ -d "$HOME_DIR/.gemini/antigravity-cli" ]; then
    local perms
    perms="$(stat -c '%a' "$HOME_DIR/.gemini/antigravity-cli" 2>/dev/null || echo '?')"
    case "$perms" in
      700|600) ok "oprávnění ~/.gemini/antigravity-cli ($perms)" ;;
      *) note "oprávnění ~/.gemini/antigravity-cli je $perms, zvažte chmod 700" ;;
    esac
  else
    note "zatím žádné přihlášení (~/.gemini/antigravity-cli neexistuje), spusťte: agy"
  fi

  local free_kb
  free_kb="$(df -Pk "$HOME_DIR" 2>/dev/null | awk 'NR==2 {print $4}')"
  case "$free_kb" in
    ''|*[!0-9]*) ;;
    *) [ "$free_kb" -lt 524288 ] && note "málo místa: $((free_kb / 1024)) MiB volných" \
         || ok "volné místo $((free_kb / 1024)) MiB" ;;
  esac

  [ "$fail" = "0" ] && echo "Vše podstatné vypadá v pořádku." \
    || echo "Něco je špatně, viz řádky CHYBA výše."
  return "$fail"
}

cmd_update() {
  local installer="$STATE_DIR/install.sh"
  [ -f "$installer" ] || {
    echo "Chyba: uložená kopie instalátoru chybí. Spusťte znovu původní install.sh." >&2
    exit 1
  }
  exec bash "$installer" --mode "$MODE" --distro "$DISTRO" --yes "$@"
}

remove_rc_block() {
  local file="$1" tmp
  [ -f "$file" ] || return 0
  grep -qF "$RC_BEGIN" "$file" || return 0
  tmp="$file.tmp.$$"
  awk -v b="$RC_BEGIN" -v e="$RC_END" '
    $0 == b { skip = 1; next }
    $0 == e { skip = 0; next }
    !skip { print }
  ' "$file" > "$tmp" && mv "$tmp" "$file"
}

cmd_uninstall() {
  local purge=0 remove_distro=0 assume_yes=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --purge) purge=1 ;;
      --remove-distro) remove_distro=1 ;;
      --yes|-y) assume_yes=1 ;;
      *) echo "Neznámá volba: $1" >&2; exit 2 ;;
    esac
    shift
  done

  if [ "$assume_yes" != "1" ]; then
    local answer=""
    printf 'Odinstalovat agy z Termuxu? Přihlášení a nastavení zůstanou. [y/N] '
    IFS= read -r answer || answer=""
    case "$answer" in y|Y|yes|ano) ;; *) echo "Zrušeno."; return 0 ;; esac
  fi

  # Wrapper a správce mažeme jen když jsou opravdu naše.
  if [ -f "$WRAPPER" ] && grep -q "$MARKER" "$WRAPPER" 2>/dev/null; then rm -f "$WRAPPER"; fi
  rm -f "$REAL_BIN" "$REAL_BIN.prev"
  rmdir "$LIB_DIR" 2>/dev/null || true

  if [ "$MODE" = "proot" ] && command -v proot-distro >/dev/null 2>&1; then
    proot-distro login "$DISTRO" -- /bin/sh -c \
      'rm -rf /root/.local/lib/antigravity-cli; grep -q antigravity-cli-termux /usr/local/bin/xdg-open 2>/dev/null && rm -f /usr/local/bin/xdg-open; true' \
      2>/dev/null || echo "Varování: binárku uvnitř $DISTRO se nepodařilo odstranit."
    if [ "$remove_distro" = "1" ]; then
      if [ "$CREATED_DISTRO" = "1" ]; then
        proot-distro remove "$DISTRO" || echo "Varování: distro $DISTRO se nepodařilo odstranit."
      else
        echo "Distro $DISTRO nevytvořil instalátor, nechávám ho být."
      fi
    fi
  fi

  remove_rc_block "$HOME_DIR/.bashrc"
  remove_rc_block "$HOME_DIR/.zshrc"
  remove_rc_block "$HOME_DIR/.config/fish/config.fish"

  rm -rf "$STATE_DIR" "$CONFIG_DIR"

  if [ "$purge" = "1" ]; then
    # Mazání přihlášení jen na výslovné přání a jen přesnou cestu.
    rm -rf "$HOME_DIR/.gemini/antigravity-cli"
    echo "Smazal jsem i přihlášení a nastavení (~/.gemini/antigravity-cli)."
  else
    echo "Přihlášení a nastavení v ~/.gemini/antigravity-cli zůstávají."
  fi

  if [ -f "$MANAGER" ] && grep -q "$MARKER" "$MANAGER" 2>/dev/null; then rm -f "$MANAGER"; fi
  echo "Hotovo. V otevřeném shellu ještě spusťte: hash -r"
}

case "${1:-help}" in
  status) shift; cmd_status "$@" ;;
  doctor) shift; cmd_doctor "$@" ;;
  update) shift; cmd_update "$@" ;;
  uninstall) shift; cmd_uninstall "$@" ;;
  version) version ;;
  help|-h|--help)
    cat <<'EOF'
Použití: agy-termux <příkaz>

  status       režim, verze a cesty
  doctor       diagnostika prostředí
  update       aktualizace přes uložený instalátor
  uninstall    odinstalace (volby: --purge, --remove-distro, --yes)
  version      verze agy
EOF
    ;;
  *) echo "Neznámý příkaz: $1 (viz agy-termux help)" >&2; exit 2 ;;
esac
MANAGER_EOF
}

finish_install() {
  local mode="$1"
  write_wrapper
  write_manager
  write_config
  write_state "$mode"
  install_shell_rc
  # Uložíme kopii instalátoru pro `agy-termux update`. Při spuštění
  # přes curl pipe ($0 = bash) si ji stáhneme z repozitáře.
  mkdir -p "$STATE_DIR"
  if [ -f "$0" ] && [ "$0" != "bash" ]; then
    cp "$0" "$STATE_DIR/install.sh" 2>/dev/null && chmod 755 "$STATE_DIR/install.sh" || true
  else
    local self_url="${AGY_TERMUX_INSTALLER_URL:-https://raw.githubusercontent.com/eMdaHed/antigravity-cli-termux/main/install.sh}"
    curl -fsSL "$self_url" -o "$STATE_DIR/install.sh" 2>/dev/null \
      && chmod 755 "$STATE_DIR/install.sh" \
      || warn "Kopii instalátoru pro aktualizace se nepodařilo uložit."
  fi
  log ""
  log "Hotovo. Režim: $mode, verze: ${INSTALLED_VERSION:-neznámá}"
  log "Další kroky:"
  log "  hash -r        # nebo otevřete nový shell"
  log "  agy            # první spuštění = přihlášení přes prohlížeč"
  log "  agy-termux doctor"
}

# --- nativní režim -----------------------------------------------------------

download_official_installer() {
  local dest="$1"
  curl -fsSL "$OFFICIAL_INSTALL_URL" -o "$dest" || return 1
  [ -s "$dest" ] || return 1
  if command -v sha256sum >/dev/null 2>&1; then
    log "Oficiální instalátor stažen, SHA-256: $(sha256sum "$dest" | awk '{print $1}')"
  fi
}

test_native_binary() {
  [ -x "$REAL_BIN" ] || return 1
  INSTALLED_VERSION="$(
    AGY_CLI_DISABLE_AUTO_UPDATE=true \
    TMPDIR="${TMPDIR:-$PREFIX_DIR/tmp}" \
    SSL_CERT_FILE="${SSL_CERT_FILE:-$PREFIX_DIR/etc/tls/cert.pem}" \
    "$REAL_BIN" --version 2>/dev/null | head -n 1
  )" || return 1
  [ -n "$INSTALLED_VERSION" ]
}

install_native() {
  ensure_host_deps
  mkdir -p "$BIN_DIR" "$LIB_DIR" "$STATE_DIR" "$CONFIG_DIR" "$PREFIX_DIR/tmp"

  local tmp_installer
  tmp_installer="$(mktemp "$PREFIX_DIR/tmp/agy-official-install.XXXXXX.sh")"

  if ! download_official_installer "$tmp_installer"; then
    rm -f "$tmp_installer"
    warn "Oficiální instalátor se nepodařilo stáhnout z $OFFICIAL_INSTALL_URL"
    return 1
  fi

  # Oficiální instalátor při existující binárce jen skončí, proto starou
  # verzi odsuneme a při selhání ji vrátíme (rollback).
  local had_previous=0
  if [ -e "$REAL_BIN" ]; then
    mv "$REAL_BIN" "$REAL_BIN.prev"
    had_previous=1
  fi

  snapshot_rc
  local status=0
  bash "$tmp_installer" --dir "$LIB_DIR" || status=$?
  restore_rc
  rm -f "$tmp_installer"

  if [ "$status" != "0" ] || ! test_native_binary; then
    warn "Nativní Android build na tomto zařízení nefunguje (instalátor: $status)."
    rm -f "$REAL_BIN"
    if [ "$had_previous" = "1" ]; then
      mv "$REAL_BIN.prev" "$REAL_BIN"
      warn "Vrátil jsem předchozí verzi binárky."
    fi
    return 1
  fi

  rm -f "$REAL_BIN.prev"
  CREATED_DISTRO=0
  finish_install "native"
}

# --- PRoot režim -------------------------------------------------------------

install_proot() {
  ensure_host_deps
  if ! command -v proot-distro >/dev/null 2>&1; then
    pkg_install proot-distro
  fi
  mkdir -p "$BIN_DIR" "$STATE_DIR" "$CONFIG_DIR"

  # Předchozí stav: pokud jsme distro vytvořili minule, pamatujeme si to.
  local previous_created
  previous_created="$(read_kv "$STATE_FILE" created_distro)"
  CREATED_DISTRO="${previous_created:-0}"

  if timeout 30 proot-distro login "$DISTRO" -- /bin/true 2>/dev/null; then
    log "Distro $DISTRO už existuje, použiji ho."
  else
    log "Distro $DISTRO zatím neexistuje. Stažení Ubuntu rootfs zabere pár set MB."
    confirm "Stáhnout a nainstalovat distro $DISTRO přes proot-distro?" \
      || die "Bez distra PRoot režim nejde. Zkuste --mode native, nebo potvrďte stažení."
    proot-distro install "$DISTRO" || die "proot-distro install $DISTRO selhalo."
    CREATED_DISTRO=1
  fi

  log "Instaluji oficiální agy uvnitř $DISTRO…"
  local guest_script
  guest_script="$(cat <<GUEST_EOF
set -eu
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends curl ca-certificates git ripgrep
mkdir -p /root/.local/lib/antigravity-cli
cd /root/.local/lib/antigravity-cli
had_previous=0
if [ -e agy ]; then mv agy agy.prev; had_previous=1; fi
tmp_installer="\$(mktemp /tmp/agy-official-install.XXXXXX.sh)"
if ! curl -fsSL "$OFFICIAL_INSTALL_URL" -o "\$tmp_installer"; then
  rm -f "\$tmp_installer"
  [ "\$had_previous" = "1" ] && mv agy.prev agy
  echo "Stažení oficiálního instalátoru selhalo." >&2
  exit 1
fi
status=0
bash "\$tmp_installer" --dir /root/.local/lib/antigravity-cli || status=\$?
rm -f "\$tmp_installer"
if [ "\$status" != "0" ] || ! AGY_CLI_DISABLE_AUTO_UPDATE=true ./agy --version >/dev/null 2>&1; then
  rm -f agy
  [ "\$had_previous" = "1" ] && mv agy.prev agy
  echo "Instalace agy uvnitř distra selhala, předchozí verze je zpět." >&2
  exit 1
fi
rm -f agy.prev
# OAuth odkazy z distra mají otevřít Android prohlížeč.
cat > /usr/local/bin/xdg-open <<'XDG_EOF'
#!/bin/sh
# antigravity-cli-termux-managed
exec /data/data/com.termux/files/usr/bin/termux-open-url "\$@"
XDG_EOF
chmod 755 /usr/local/bin/xdg-open
AGY_CLI_DISABLE_AUTO_UPDATE=true ./agy --version
GUEST_EOF
)"

  local guest_output
  if ! guest_output="$(proot-distro login "$DISTRO" -- /bin/bash -lc "$guest_script")"; then
    printf '%s\n' "$guest_output" >&2
    die "Instalace uvnitř distra $DISTRO selhala."
  fi
  printf '%s\n' "$guest_output"
  INSTALLED_VERSION="$(printf '%s\n' "$guest_output" | tail -n 1)"

  finish_install "proot"

  # Ověření přes hotový wrapper (bind HOME, pracovní adresář, env).
  if ! AGY_CLI_DISABLE_AUTO_UPDATE=true bash "$WRAPPER" --version >/dev/null 2>&1; then
    die "Wrapper v PRoot režimu nefunguje. Diagnostika: agy-termux doctor"
  fi
}

# --- hlavní běh --------------------------------------------------------------

check_environment

if [ "$DRY_RUN" = "1" ]; then
  log "Dry-run, nic neměním."
  log "  režim:        $MODE"
  log "  PREFIX:       $PREFIX_DIR"
  log "  wrapper:      $WRAPPER"
  log "  správce:      $MANAGER"
  log "  nativní cíl:  $REAL_BIN (oficiální Android build z $OFFICIAL_INSTALL_URL)"
  log "  PRoot distro: $DISTRO (jen při selhání nativního režimu, po potvrzení)"
  log "  shell rc:     $([ "$NO_SHELL_RC" = "1" ] && echo 'beze změny' || echo 'přidám označený PATH blok')"
  exit 0
fi

if [ "$SETUP_STORAGE" = "1" ]; then
  if command -v termux-setup-storage >/dev/null 2>&1; then
    log "Žádám o přístup k úložišti (termux-setup-storage)…"
    termux-setup-storage || warn "termux-setup-storage selhalo, pokračuji bez něj."
  else
    warn "termux-setup-storage není k dispozici."
  fi
fi

case "$MODE" in
  native)
    install_native || die "Nativní instalace selhala. Záložní cesta: bash install.sh --mode proot"
    ;;
  proot)
    install_proot
    ;;
  auto)
    if install_native; then
      :
    else
      case "$FALLBACK_PROOT" in
        yes) install_proot ;;
        no)  die "Nativní režim selhal a PRoot fallback je zakázaný (--no-fallback)." ;;
        *)
          warn "Nativní build nefunguje. Záložní možnost je Ubuntu přes proot-distro (větší, pomalejší start, ale glibc prostředí)."
          if confirm "Nainstalovat záložní PRoot režim?"; then
            install_proot
          else
            die "Instalace nedokončena. PRoot režim spustíte: bash install.sh --mode proot"
          fi
          ;;
      esac
    fi
    ;;
esac
