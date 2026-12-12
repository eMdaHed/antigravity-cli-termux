# Antigravity CLI (`agy`) pro Termux

Instalátor a wrapper, které přizpůsobí oficiální Google Antigravity CLI
prostředí Termuxu na Androidu — včetně aktualizace, diagnostiky
a čisté odinstalace.

## Proč to není jen `curl … | bash`

Historicky oficiální Linux ARM64 binárka v Termuxu padala: je linkovaná
proti glibc, zatímco Termux běží na Android Bionic libc, a navíc
TCMalloc předpokládal 48bitový virtuální adresní prostor, který řada
Android zařízení nemá (39 bitů). Komunita to obcházela patchováním
binárky nebo celým Ubuntu v PRootu.

Od verze **1.2.15** ale Google vydává i nativní Android build a oficiální
instalátor ho v Termuxu sám vybere (detekuje `uname -o` = `Android`).
Patchování binárky proto už není potřeba a tenhle instalátor ho
**nedělá**. Místo toho řeší to, co v Termuxu pořád chybí:

- stažení oficiálního instalátoru do souboru (ne slepé `curl | bash`),
  výpis jeho SHA-256; samotná binárka se ověřuje SHA-512 manifestem
  uvnitř oficiálního instalátoru,
- instalaci do `~/.local/lib/antigravity-cli/agy` a malý wrapper
  `~/.local/bin/agy`, který nastaví `TMPDIR` do Termuxu, CA certifikáty
  (`SSL_CERT_FILE`), prohlížeč pro OAuth (`BROWSER=termux-open-url`),
  `PATH` a na úzkém displeji skryje logo (`AGY_CLI_HIDE_LOGO`),
- zálohu cizího `agy`, které už na místě leží (nikdy se nemaže potichu),
- rollback: když nová binárka neprojde `agy --version`, vrátí se stará,
- označený blok v `.bashrc` / `.zshrc` / `config.fish` (jde čistě odebrat),
- správce `agy-termux` pro `status`, `doctor`, `update` a `uninstall`,
- záložní **PRoot režim** pro zařízení, kde nativní build přesto neběží.

## Požadavky

- Termux z **F-Droidu nebo GitHubu** (verze z Google Play je zastaralá),
- 64bit zařízení (aarch64, případně x86_64),
- připojení k internetu; pro PRoot režim navíc pár set MB místa.

## Instalace

Jedním příkazem přímo z GitHubu:

```bash
curl -fsSL https://raw.githubusercontent.com/eMdaHed/antigravity-cli-termux/main/install.sh | bash
hash -r
agy --version
```

Nebo z naklonovaného repozitáře (umožní předem projít skripty a `--dry-run`):

```bash
git clone https://github.com/eMdaHed/antigravity-cli-termux.git
cd antigravity-cli-termux
bash install.sh --dry-run   # volitelně: jen plán, nic se nemění
bash install.sh
hash -r
agy --version
agy                         # první spuštění = přihlášení přes prohlížeč
```

Výchozí režim `auto` zkusí nativní Android build. Když na zařízení
nefunguje, zeptá se na záložní PRoot režim (Ubuntu přes `proot-distro`).
Vynutit jeden z režimů jde takto:

```bash
bash install.sh --mode native          # jen nativní, žádný fallback
bash install.sh --mode proot           # rovnou Ubuntu v PRootu
bash install.sh --yes                  # bez dotazů (vč. stažení rootfs)
bash install.sh --minimal              # bez git/ripgrep navíc
bash install.sh --wake-lock            # držet wake-lock během běhu agy
bash install.sh --disable-auto-update   # aktualizovat jen ručně
bash install.sh --setup-storage        # vyžádat přístup k /storage
bash install.sh --help                 # všechny volby
```

## Režimy

| | nativní (výchozí) | PRoot |
|---|---|---|
| binárka | oficiální Android/Bionic build | oficiální Linux/glibc build v Ubuntu |
| start | okamžitý | pomalejší (ptrace) |
| místo | jen binárka | + Ubuntu rootfs |
| projekty | přímo v Termuxu | Termux `HOME` je bind-mountnutý na stejné cestě, pracovní adresář se zachovává |
| přihlášení | `~/.gemini/antigravity-cli` | uvnitř distra v `/root/.gemini/antigravity-cli` |
| nástroje agenta | Termux balíčky (`pkg`) | Ubuntu balíčky (`apt`) |

PRoot není bezpečnostní hranice — je to kompatibilní vrstva. Agent má
v obou režimech přístup k souborům, které mu zpřístupníte, proto
nepotvrzujte příkazy naslepo a zvažte sandbox nastavení agy.

## Správa

```bash
agy-termux status     # režim, verze, cesty
agy-termux doctor     # diagnostika: PATH, certifikáty, DNS, OAuth, místo…
agy-termux update     # aktualizace přes uložený instalátor (s rollbackem)
agy-termux uninstall  # odinstalace; přihlášení a nastavení zůstanou
```

Odinstalace s úplným úklidem:

```bash
agy-termux uninstall --purge           # smaže i ~/.gemini/antigravity-cli
agy-termux uninstall --remove-distro   # smaže i Ubuntu, pokud ho vytvořil instalátor
bash uninstall.sh                      # totéž bez správce
```

Distro, které existovalo už před instalací, se nikdy nemaže — instalátor
si pamatuje, jestli ho vytvořil on.

## Nastavení wrapperu

`~/.config/antigravity-termux/config` (čte se jako prosté `klíč=hodnota`,
nic se nespouští):

```ini
wake_lock=0            # 1 = termux-wake-lock po dobu běhu agy
hide_logo=auto         # auto | always | never
disable_auto_update=0  # 1 = AGY_CLI_DISABLE_AUTO_UPDATE=true
```

Wake-lock pomáhá proti Android „phantom process killeru“ při dlouhých
úlohách, ale drží zařízení vzhůru — zapínejte ho vědomě.

## Řešení problémů

- **`agy: command not found`** — otevřete nový shell, nebo `hash -r`.
  `agy-termux doctor` řekne, jestli je `~/.local/bin` v `PATH`.
- **OAuth odkaz se neotevře** — nainstalujte Termux:API aplikaci
  a balíček (`bash install.sh --with-termux-api`), případně odkaz
  zkopírujte ručně; agy umí i přihlášení vložením kódu.
- **DNS / TLS chyby** — `pkg install ca-certificates`, zkontrolujte
  `doctor` výpis pro `resolv.conf` a CA bundle.
- **Nativní build padá** — `bash install.sh --mode proot`. Staré návody
  s patchováním TCMalloc/VA39 už pro aktuální verze nejsou potřeba.
- **Aktualizace se zasekla** (`update.lock`) — smažte
  `~/.gemini/antigravity-cli/updater/update.lock` a zkuste `agy-termux update`.
- **Málo místa** — PRoot režim potřebuje rootfs navíc; `doctor` volné
  místo hlásí.

## Bezpečnost

- Stahuje se pouze oficiální instalátor z `https://antigravity.google`
  a binárka, kterou si sám ověří proti SHA-512 manifestu.
- Žádná binárka se nepatchuje a nestahuje se žádný cizí předpatchovaný build.
- Cizí existující `agy` se zálohuje, ne přepisuje potichu.
- Shell konfigurace se mění jen v označeném bloku; změny, které si
  oficiální instalátor udělá sám, se vrací zpět.
- Přihlášení se při odinstalaci maže jen s výslovným `--purge`.

## Testy

```bash
bash tests/run-tests.sh
```

Testy běží v simulovaném Termux prostředí (falešné `HOME`/`PREFIX`,
mockované `pkg`, `curl` a `proot-distro`) a ověřují nativní instalaci,
aktualizaci s rollbackem, PRoot fallback, zálohu cizího `agy`,
dry-run a odinstalaci.

Ověřeno i na reálném zařízení (aarch64, 2026-12-12): instalace jedním
příkazem z GitHubu prošla v nativním režimu bez PRoot fallbacku,
`agy-termux doctor` hlásil vše OK, přihlášení přes prohlížeč proběhlo
a `agy` odpovídá. Po vlastní instalaci přesto vždy ověřte
`agy --version` a `agy-termux doctor`.

## Licence

Skripty v tomto balíčku: MIT (viz `LICENSE`). Antigravity CLI samotné
je proprietární software Googlu a řídí se jeho podmínkami.
