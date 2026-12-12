#!/data/data/com.termux/files/usr/bin/bash
# Odinstalace antigravity-cli z Termuxu.
# Přednostně použije správce agy-termux; když už neexistuje, uklidí ručně.
# Přihlášení a nastavení (~/.gemini/antigravity-cli) se mažou jen s --purge.
set -uo pipefail

HOME_DIR="${HOME:?HOME není nastavené}"
BIN_DIR="$HOME_DIR/.local/bin"
MANAGER="$BIN_DIR/agy-termux"

if [ -x "$MANAGER" ]; then
  exec bash "$MANAGER" uninstall "$@"
fi

echo "Správce agy-termux chybí, uklízím ručně."
PURGE=0
for arg in "$@"; do
  case "$arg" in
    --purge) PURGE=1 ;;
    --yes|-y|--remove-distro) ;;
    *) echo "Neznámá volba: $arg" >&2; exit 2 ;;
  esac
done

# Mažeme jen soubory s naší značkou, cizí agy necháváme být.
for f in "$BIN_DIR/agy" "$MANAGER"; do
  if [ -f "$f" ] && grep -q "antigravity-cli-termux-managed" "$f" 2>/dev/null; then
    rm -f "$f"
  fi
done
rm -rf "$HOME_DIR/.local/lib/antigravity-cli" \
       "$HOME_DIR/.local/share/antigravity-termux" \
       "$HOME_DIR/.config/antigravity-termux"

for rc in "$HOME_DIR/.bashrc" "$HOME_DIR/.zshrc" "$HOME_DIR/.config/fish/config.fish"; do
  [ -f "$rc" ] || continue
  grep -qF "# >>> antigravity-cli-termux >>>" "$rc" || continue
  tmp="$rc.tmp.$$"
  awk '
    $0 == "# >>> antigravity-cli-termux >>>" { skip = 1; next }
    $0 == "# <<< antigravity-cli-termux <<<" { skip = 0; next }
    !skip { print }
  ' "$rc" > "$tmp" && mv "$tmp" "$rc"
done

if [ "$PURGE" = "1" ]; then
  rm -rf "$HOME_DIR/.gemini/antigravity-cli"
  echo "Smazal jsem i přihlášení a nastavení."
else
  echo "Přihlášení a nastavení v ~/.gemini/antigravity-cli zůstávají."
fi
echo "Hotovo. V otevřeném shellu ještě spusťte: hash -r"
