{ pkgs, lib, ... }:

let
  # Chromium gibt es in nixpkgs nur für Linux – auf dem Mac nimmt marp das installierte Google Chrome
  chrome =
    if pkgs.stdenv.isDarwin then
      "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    else
      "${pkgs.chromium}/bin/chromium";
in
{
  # marp-cli aus nixpkgs (bewährt wie im KP-Devenv), Chromium/Chrome für PDF/PNG-Rendering
  packages =
    with pkgs;
    [
      marp-cli
      # Labs L5/L6: ring_allreduce.py und incast.sh-Auswertung (iperf3-JSON)
      python3
    ]
    ++ lib.optional stdenv.isLinux chromium;

  # Node für Slidev (npx, siehe scripts.slidev)
  languages.javascript = {
    enable = true;
    package = pkgs.nodejs_22;
  };

  env = {
    # marp-cli nutzt Chromium/Chrome über CHROME_PATH statt des gepuppeteerten Downloads
    CHROME_PATH = chrome;
    PUPPETEER_SKIP_DOWNLOAD = "true";
    PUPPETEER_SKIP_CHROMIUM_DOWNLOAD = "true";
  };

  # Slidev über npx — Cache landet in ~/.npm/_npx, damit kein node_modules
  # in das Nextcloud-synchronisierte Verzeichnis gelangt.
  # Präsentieren:   slidev <deck>.md          (öffnet Browser, Presenter-Modus: http://localhost:3030/presenter)
  # PDF-Export:     slidev export <deck>.md   (benötigt einmalig: npx playwright install chromium;
  #                                            unter NixOS ggf. fehlende System-Libs — im Zweifel
  #                                            die Folien als PDF über marp rendern)
  # Neues Deck:     slidev-new <verzeichnis>
  scripts.slidev.exec = "exec npx --yes --package @slidev/cli --package @slidev/theme-default slidev \"$@\"";
  scripts.slidev-new.exec = "exec npx --yes create-slidev \"$@\"";

  # Marp-Decks -> Slidev-Fassung in slidev/ (Marp bleibt kanonisch, siehe tools/to-slidev.mjs)
  scripts.slidev-convert.exec = ''
    exec node "$DEVENV_ROOT/tools/to-slidev.mjs" "$@"
  '';

  # Slidev-Fassung aller Decks erzeugen und als statische Site nach slidev/dist/<n>/ bauen
  scripts.slidev-build.exec = ''
    set -e
    cd "$DEVENV_ROOT"
    node tools/to-slidev.mjs "$@"
    cd slidev
    for f in [0-9]-AdvCompNet-*.md; do
      echo "==> slidev build $f"
      npx --yes --package @slidev/cli --package @slidev/theme-default \
        slidev build "$f" --base ./ --out "dist/''${f%.md}"
    done
  '';

  # Live-Vorschau: Marp-Decks beobachten und bei Änderung neu konvertieren; daneben läuft
  # der Slidev-Dev-Server (Hot-Reload). Ohne Argument wird das zuletzt geänderte Deck gezeigt,
  # Port 3030 (überschreibbar als zweites Argument).
  # Wichtig: Slidev weicht bei belegtem Port still auf 3031/3032 aus — dann schaut die offene
  # Browser-Registerkarte auf die alte Instanz und lädt nie neu. Deshalb prüfen wir den Port
  # vorher und brechen mit Hinweis ab.
  scripts.slidev-watch.exec = ''
    set -e
    cd "$DEVENV_ROOT"
    node tools/to-slidev.mjs >/dev/null
    deck="''${1:-$(ls -t [0-9]-AdvCompNet-*.md | head -1)}"
    if [ ! -f "$deck" ]; then
      echo "Fehler: Deck nicht gefunden: '$deck'" >&2
      echo "Verfügbare Decks: $(ls [0-9]-AdvCompNet-*.md 2>/dev/null | tr '\n' ' ')" >&2
      exit 1
    fi
    port="''${2:-3030}"
    # Belegten Port familienneutral erkennen (Slidev lauscht je nach Auflösung auf [::1] oder
    # 127.0.0.1 — ein Test nur gegen IPv4 übersieht eine laufende Instanz).
    belegt=""
    if command -v ss >/dev/null 2>&1; then
      belegt=$(ss -ltn 2>/dev/null | awk -v p="$port" '$4 ~ (":" p "$") { print "ja"; exit }')
    fi
    if [ "$belegt" = "ja" ]; then
      echo "FEHLER: Port $port ist belegt — dort läuft noch eine ältere Slidev-Instanz."
      echo "  Finden:      pgrep -af '\\.bin/slidev'   (bzw. die Terminalfenster der alten Starts)"
      echo "  Beenden:     das alte Fenster mit Strg-C schließen, oder:  kill <PID>"
      echo "  Oder bewusst einen anderen Port wählen:  devenv shell -- slidev-watch $deck 3035"
      echo "  (Wichtig: dann im Browser die neue URL öffnen — eine alte Registerkarte lädt nie neu.)"
      exit 1
    fi
    echo "Präsentiere slidev/$deck — Änderungen an den Marp-Decks werden automatisch übernommen."
    echo "  Vorschau:  http://localhost:$port/   (diese URL im Browser öffnen; eine alte"
    echo "             slidev/dist-Registerkarte ist ein statischer Schnappschuss und lädt NIE neu)"
    echo "  Jede Speicherung erscheint hier als Zeile „[hh:mm:ss] Marp-Decks neu konvertiert“."
    (
      last=""
      while true; do
        state=$(stat -c %Y [0-9]-AdvCompNet-*.md | tr '\n' ' ')
        if [ "$state" != "$last" ]; then
          last="$state"
          node tools/to-slidev.mjs >/dev/null && echo "[$(date +%H:%M:%S)] Marp-Decks neu konvertiert"
        fi
        sleep 1
      done
    ) &
    watcher=$!
    trap 'kill $watcher 2>/dev/null || true' INT TERM EXIT
    cd slidev
    npx --yes --package @slidev/cli --package @slidev/theme-default slidev "$deck" --port "$port"
  '';

  # Überlaufmessung der gerenderten Slidev-Fassung (benötigt frisches slidev-build)
  scripts.slidevcheck.exec = ''
    exec node "$DEVENV_ROOT/tools/slidevcheck.mjs" "$@"
  '';

  # Alle Kapitel-Decks als PDF rendern (marp); Abbruch beim ersten Fehler
  scripts.pdfs.exec = ''
    set -e
    cd "$DEVENV_ROOT"
    for f in [0-9]-AdvCompNet-*.md; do
      echo "==> marp --pdf $f"
      marp --allow-local-files --html --pdf --output "''${f%.md}.pdf" "$f"
    done
  '';

  # Öffentliche Fassung bauen wie die CI: copyright-Zeilen streichen, PDFs rendern, Index erzeugen
  # (Ergebnis in public/ — wird nicht committet; die CI baut es für GitHub Pages).
  scripts.pages.exec = ''
    set -e
    cd "$DEVENV_ROOT"
    rm -rf public
    mkdir -p public
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    ln -s "$PWD/figures" "$tmp/figures"
    for f in [0-9]-AdvCompNet-*.md; do
      sed '/figures\/[a-z0-9-]*\/copyright\//d' "$f" > "$tmp/$f"
      echo "==> marp --pdf $f (ohne copyright-Bilder)"
      marp --allow-local-files --html --pdf --output "$PWD/public/''${f%.md}.pdf" "$tmp/$f"
    done
    node tools/site.mjs public
  '';

  # DoD-Prüfung: Folien-Dichte, Marker-Konvention, Abschlussfolien (PLANNED-CHANGES.md Abschnitt 0/8)
  scripts.slidecheck.exec = ''
    exec node "$DEVENV_ROOT/tools/slidecheck.mjs" "$@"
  '';

  # Link-Check über alle Decks (und optional Lab-Sheets); 403/405/401 gelten als "prüfen", nicht als tot
  scripts.linkcheck.exec = ''
    exec node "$DEVENV_ROOT/tools/linkcheck.mjs" "$@"
  '';

  # Beides zusammen — vor jedem Semesterstart bzw. vor dem Commit einer Phase.
  # Beide Exit-Codes werden gesammelt; der erste Verstoß bestimmt den Exit-Code (CI-tauglich).
  scripts.check.exec = ''
    cd "$DEVENV_ROOT"
    rc=0
    node tools/slidecheck.mjs "$@" || rc=$?
    node tools/linkcheck.mjs "$@" || rc=$?
    exit $rc
  '';

  enterShell = ''
    echo "marp $(marp --version) · node $(node --version)"
    echo "  pdfs         — alle Kapitel-Decks als PDF rendern"
    echo "  slidecheck   — Folien-Dichte/Marker gegen die DoD prüfen"
    echo "  linkcheck    — alle Links der Decks prüfen"
    echo "  check        — slidecheck + linkcheck (Exit-Code != 0 bei Verstoß)"
    echo "  slidev <deck>.md — Präsentieren (Presenter-Modus)"
    echo "  slidev-convert   — Marp-Decks nach slidev/ übersetzen (Marp bleibt kanonisch)"
    echo "  slidev-build     — Slidev-Fassung erzeugen und nach slidev/dist/ bauen"
    echo "  slidev-watch [deck.md] — live: Marp-Änderung -> Slidev-Vorschau (Hot-Reload)"
    echo "  slidevcheck      — gerenderte Slidev-Folien auf Überlauf prüfen (Exit 1)"
  '';
}
