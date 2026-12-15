#!/bin/bash
# Entrypoint fuer den Ente-Backup-Container
#
#   schedule             -> (Standard) wartet auf den Wochentermin und sichert dann alle Konten
#   once                 -> sofort einmal sichern, danach Ende
#   login <name>         -> meldet ein Ente-Konto unter dem Namen <name> an (interaktiv)
#   <alles andere>       -> wird direkt an die Ente CLI weitergereicht (z. B. "account list")
set -uo pipefail

PUID="${PUID:-1000}"
PGID="${PGID:-10}"
ACCOUNTS="${ACCOUNTS:-}"
EXPORT_WEEKDAY="${EXPORT_WEEKDAY:-7}"      # 1 = Montag ... 7 = Sonntag
EXPORT_HOUR="${EXPORT_HOUR:-3}"            # Stunde (0-23)
RUN_ON_START="${RUN_ON_START:-false}"
EXCLUDE_SHARED="${EXCLUDE_SHARED:-true}"
EXPORT_JOBS="${EXPORT_JOBS:-16}"                   # gleichzeitige Downloads (Standard der CLI: 16)
MERGED_DIR="/export/${MERGED_DIR_NAME:-Alle Fotos}"
SYNC_DIR="/export/.ente-sync"
VAULT_KEY_FILE="/cli-data/vault-key"
STAMP_FILE="/cli-data/last-export"

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }
as_user() { setpriv --reuid="$PUID" --regid="$PGID" --clear-groups -- "$@"; }

# ---------- Vorbereitung ----------
mkdir -p /cli-data "$ENTE_CLI_HOME" /export "$SYNC_DIR"
chown "$PUID:$PGID" /export "$SYNC_DIR"
chown -R "$PUID:$PGID" /cli-data

# Ohne Schluesselbund braucht die CLI einen festen Vault-Schluessel. Einmalig erzeugen.
if [ ! -s "$VAULT_KEY_FILE" ]; then
    log "Erzeuge Vault-Schluessel in $VAULT_KEY_FILE"
    ( umask 077; as_user ente vault key generate > "$VAULT_KEY_FILE" ) || { log "FEHLER: Vault-Schluessel konnte nicht erzeugt werden."; exit 1; }
    chown "$PUID:$PGID" "$VAULT_KEY_FILE"
fi
ENTE_CLI_VAULT_KEY="$(tr -d '\r\n' < "$VAULT_KEY_FILE")"
export ENTE_CLI_VAULT_KEY

# ---------- Export ----------
export_account() {
    local name="$1" target="$SYNC_DIR/$1"
    local args=(photos export "$target" --account "$name" --no-input --hardlinks --jobs "$EXPORT_JOBS")
    [ "$EXCLUDE_SHARED" = "true" ] && args+=(--exclude-shared)
    mkdir -p "$target" && chown "$PUID:$PGID" "$target"
    log "Exportiere Konto '$name' ..."
    if as_user ente "${args[@]}"; then
        log "Konto '$name' fertig."
        return 0
    fi
    log "FEHLER beim Export von Konto '$name'."
    return 1
}

# Baut den gemeinsamen Ordner aus Hardlinks neu auf (belegt keinen zusaetzlichen Speicher).
# Verlinkt alle Dateien eines Kontos in den gemeinsamen Ordner.
#  - Name frei                     -> Hardlink anlegen
#  - gleiche Datei / gleicher Inhalt -> ueberspringen (z. B. gemeinsames Album doppelt exportiert)
#  - gleicher Name, anderer Inhalt -> als "Name (konto).ext" ablegen, damit nichts verloren geht
#  Live-Fotos (IMG_1.HEIC + IMG_1.MOV) werden gemeinsam umbenannt, damit Bild und Video zusammenbleiben.
merge_account() {
    local src="$1" dst="$2" label="$3"
    local rel file target dir base ext n linked=0 renamed=0
    local -a files=()
    local -A conflict=()

    # Dateiliste (ohne Verwaltungs- und temporaere Dateien der CLI und ohne die
    # Metadaten-Ordner "Album/metadata/*.json" - die bleiben im Arbeitsordner .ente-sync)
    while IFS= read -r -d '' rel; do files+=("${rel#./}"); done < <(
        cd "$src" && find . -type f ! -path './export.json' ! -path '*/metadata.json' \
                         ! -path './*/metadata/*' ! -path '*/.*' ! -name '*.tmp.*' -print0)

    split_name() {   # setzt base (Pfad ohne Endung) und ext (".jpg" oder "")
        file="${1##*/}"
        if [[ "$file" == *.* && "$file" != .* ]]; then base="${1%.*}"; ext=".${1##*.}"; else base="$1"; ext=""; fi
    }

    # 1. Durchgang: welche Namen (ohne Endung) kollidieren mit einer ANDEREN Datei?
    for rel in "${files[@]}"; do
        target="$dst/$rel"
        if [ -e "$target" ] && [ ! "$src/$rel" -ef "$target" ] && ! cmp -s "$src/$rel" "$target"; then
            split_name "$rel"; conflict["$base"]=1
        fi
    done

    # 2. Durchgang: verlinken, kollidierende Namen (inkl. Live-Foto-Partner) mit Kontonamen versehen
    for rel in "${files[@]}"; do
        split_name "$rel"
        if [ -n "${conflict[$base]:-}" ]; then
            target="$dst/$base ($label)$ext"; n=2
            while [ -e "$target" ] && [ ! "$src/$rel" -ef "$target" ]; do
                target="$dst/$base ($label $n)$ext"; n=$((n + 1))
            done
            [ -e "$target" ] && continue
            dir="${target%/*}"; [ -d "$dir" ] || mkdir -p "$dir"
            ln "$src/$rel" "$target" && renamed=$((renamed + 1))
        else
            target="$dst/$rel"
            [ -e "$target" ] && continue   # gleiche Datei oder gleicher Inhalt
            dir="${target%/*}"; [ -d "$dir" ] || mkdir -p "$dir"
            ln "$src/$rel" "$target" && linked=$((linked + 1))
        fi
    done
    log "  Konto '$label': $linked Dateien verlinkt, $renamed wegen Namensgleichheit umbenannt."
}

# Baut den gemeinsamen Ordner aus Hardlinks neu auf (belegt keinen zusaetzlichen Speicher).
build_merged() {
    local tmp="${MERGED_DIR}.neu" old="${MERGED_DIR}.alt" name
    log "Aktualisiere gemeinsamen Ordner '$MERGED_DIR' ..."
    rm -rf "$tmp" "$old"
    mkdir -p "$tmp"
    for name in $ACCOUNTS; do
        [ -d "$SYNC_DIR/$name" ] || continue
        merge_account "$SYNC_DIR/$name" "$tmp" "$name"
    done
    # Ordner gehoeren dem eingestellten Benutzer (Dateien behalten ihren Besitzer, da Hardlinks)
    find "$tmp" -type d -exec chown "$PUID:$PGID" {} +
    if [ -d "$MERGED_DIR" ]; then mv "$MERGED_DIR" "$old"; fi
    mv "$tmp" "$MERGED_DIR"
    rm -rf "$old"
    log "Gemeinsamer Ordner aktualisiert."
}

# Prueft, ob das Ziel-Volume Hardlinks unterstuetzt (Btrfs/ext4: ja).
check_hardlinks() {
    local a="$SYNC_DIR/.hardlink-test" b="/export/.hardlink-test"
    rm -f "$a" "$b"
    if as_user touch "$a" && as_user ln "$a" "$b" 2>/dev/null \
       && [ "$(stat -c %h "$a")" -eq 2 ]; then
        rm -f "$a" "$b"
        return 0
    fi
    rm -f "$a" "$b"
    log "FEHLER: Das Ziel-Volume unterstuetzt keine Hardlinks (oder /export liegt auf mehreren Volumes)."
    log "        Bitte /export auf ein Btrfs- oder ext4-Volume des NAS legen. Sicherung abgebrochen."
    return 1
}

run_backup() {
    if [ -z "$ACCOUNTS" ]; then
        log "FEHLER: ACCOUNTS ist leer. Bitte in docker-compose.yaml eintragen."
        return 1
    fi
    check_hardlinks || return 1
    local failed=0 has_data=0 name
    for name in $ACCOUNTS; do
        export_account "$name" || failed=1
        # Es gibt Exportdaten (aus diesem oder einem frueheren Lauf), wenn der Arbeitsordner nicht leer ist
        [ -n "$(ls -A "$SYNC_DIR/$name" 2>/dev/null)" ] && has_data=1
    done
    if [ "$has_data" -eq 0 ]; then
        log "Noch keine Exportdaten vorhanden – gemeinsamer Ordner bleibt unveraendert."
        return 1
    fi
    # Auch bei Teilfehlern aufbauen: Der Arbeitsordner behaelt alles bereits Geladene,
    # fehlgeschlagene Dateien werden beim naechsten Lauf nachgeladen.
    build_merged
    date '+%Y-%m-%d' > "$STAMP_FILE"
    if [ "$failed" -eq 0 ]; then
        log "Sicherung komplett."
    else
        log "Sicherung UNVOLLSTAENDIG: Bei mindestens einem Konto fehlen Dateien (siehe Meldungen oben)."
        log "Gemeinsamer Ordner wurde mit allem Vorhandenen aktualisiert. Fehlendes wird beim naechsten Lauf nachgeladen."
    fi
    return "$failed"
}

# ---------- Befehle ----------
case "${1:-schedule}" in
    schedule)
        log "Woechentliche Sicherung: Wochentag $EXPORT_WEEKDAY (1=Mo, 7=So), ab $EXPORT_HOUR Uhr. Konten: ${ACCOUNTS:-<keine>}"
        [ "$RUN_ON_START" = "true" ] && run_backup
        # Datum der letzten Sicherung nur einmal lesen und danach im Speicher halten:
        # Waehrend des Wartens wird nicht auf die Platten zugegriffen (Ruhezustand bleibt moeglich).
        last_run="$(cat "$STAMP_FILE" 2>/dev/null || true)"
        while true; do
            today="$(date '+%Y-%m-%d')"
            due=false
            if [ "$(date '+%-H')" -ge "$EXPORT_HOUR" ] && [ "$last_run" != "$today" ]; then
                # regulaerer Termin
                [ "$(date '+%u')" = "$EXPORT_WEEKDAY" ] && due=true
                # verpasster Termin (NAS war aus): letzte Sicherung mehr als 7 Tage her -> nachholen
                if [ -n "$last_run" ]; then
                    days=$(( ( $(date -d "$today" +%s) - $(date -d "$last_run" +%s 2>/dev/null || echo 0) ) / 86400 ))
                    if [ "$days" -gt 7 ]; then
                        log "Letzte Sicherung vor $days Tagen – wird nachgeholt."
                        due=true
                    fi
                fi
            fi
            if [ "$due" = "true" ]; then
                run_backup
                # Auch bei Fehler fuer heute als erledigt markieren, naechster Versuch naechste Woche
                last_run="$today"
                echo "$today" > "$STAMP_FILE"
            fi
            sleep 3600   # stuendlich auf die Uhr schauen (nur RAM/CPU, kein Plattenzugriff)
        done
        ;;
    once)
        run_backup
        ;;
    login)
        if [ -z "${2:-}" ]; then
            echo "Benutzung: login <name>   (z. B. login anna) – <name> muss auch in ACCOUNTS stehen"
            exit 1
        fi
        exec setpriv --reuid="$PUID" --regid="$PGID" --clear-groups -- ente account login --app photos --account "$2"
        ;;
    *)
        exec setpriv --reuid="$PUID" --regid="$PGID" --clear-groups -- ente "$@"
        ;;
esac
