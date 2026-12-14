# Ente-Backup für Ugreen NAS

Dieser Container sichert mit der offiziellen [Ente CLI](https://ente.com/help/cli/) die Fotos und Videos
mehrerer Ente-Konten einmal pro Woche auf das NAS und legt alles in **einem** gemeinsamen Ordner ab.

## Was wird gesichert?

- **Fotos und Videos** in Originalqualität. Live-Fotos werden als Bild plus Video mit gleichem Namen abgelegt.
- **Alle Alben** jedes Kontos, als je ein Unterordner pro Album.
- Der Export ist **inkrementell**: Nach dem ersten Lauf werden nur neue oder geänderte Dateien geladen.

## Wie werden Duplikate vermieden?

| Situation                                                  | Lösung                                                                                     |
|------------------------------------------------------------|--------------------------------------------------------------------------------------------|
| Gemeinsames Album, z. B. zwischen zwei Familienmitgliedern | `EXCLUDE_SHARED=true`: Jedes Album wird nur über das Konto des Besitzers exportiert.        |
| Ein Foto liegt in mehreren Alben                           | `--hardlinks`: Die Datei liegt nur einmal auf der Platte, jedes Album verweist darauf.     |
| Zwei Konten, aber ein Zielordner                           | Jedes Konto exportiert in einen versteckten Arbeitsordner. Danach wird `Alle Fotos` aus Hardlinks zusammengebaut, das kostet keinen zusätzlichen Speicherplatz. |

Ergebnis:

```
/volume1/Fotos/Ente-Backup/
├── Alle Fotos/          <- HIER schaut ihr rein: alle Alben beider Konten
│   ├── Urlaub 2025/
│   ├── Kinder/
│   └── ...
└── .ente-sync/          <- Arbeitsordner der CLI (versteckt, nicht anfassen)
    ├── anna/
    └── ben/
```

Hinweise:
- Ein Album, das euch **jemand Drittes** geteilt hat, wird mit `EXCLUDE_SHARED=true` nicht gesichert,
  weil es keinem von euch beiden gehört. Wenn ihr solche Alben habt, `EXCLUDE_SHARED` auf `"false"`
  setzen. Gemeinsame Alben landen dann zwar zweimal im Arbeitsordner, in `Alle Fotos` aber nur einmal,
  weil Dateien mit gleichem Namen **und** gleichem Inhalt nur einmal übernommen werden.
- Wenn ihr beide ein **gleichnamiges Album** habt, werden beide in `Alle Fotos` zu einem Ordner
  zusammengelegt. Haben zwei verschiedene Fotos denselben Namen (z. B. `IMG_0001.jpg` von zwei iPhones),
  wird das zweite als `IMG_0001 (ben).jpg` abgelegt. Es geht also nichts verloren.
- Vor jeder Sicherung prüft der Container, ob das Ziel-Volume Hardlinks unterstützt, und bricht sonst
  mit einer Meldung im Log ab.
- Manche Programme zählen Hardlinks bei der Ordnergröße doppelt. Der tatsächlich belegte Speicher ist
  nur einmal so groß.

## Einrichtung

### 1. Dateien aufs NAS kopieren

Den Ordner (`Dockerfile`, `entrypoint.sh`, `docker-compose.yaml`) z. B. nach `/volume1/docker/ente-backup/`
kopieren. SSH aktivieren: *Systemsteuerung → Terminal*.

### 2. `docker-compose.yaml` anpassen

- **Zielordner:** In der Zeile `- /volume1/Fotos/Ente-Backup:/export` nur den Teil **vor** dem Doppelpunkt ändern.
- **PUID/PGID:** damit die Dateien deinem Benutzer gehören. Per SSH mit `id <benutzername>` herausfinden.
- **ACCOUNTS:** frei gewählte Namen für die Konten, z. B. `"anna ben"`.
- **Termin:** `EXPORT_WEEKDAY` (1=Mo … 7=So) und `EXPORT_HOUR`. Standard ist Sonntag zwischen 3 und 4 Uhr.
  War das NAS zum Termin aus, wird die Sicherung nachgeholt, sobald die letzte mehr als 7 Tage
  zurückliegt (ebenfalls ab `EXPORT_HOUR`).

### 3. Image bauen

```sh
cd /volume1/docker/ente-backup
sudo docker compose build
```

Dabei wird die neueste offizielle Ente CLI heruntergeladen und per Prüfsumme kontrolliert.

### 4. Beide Konten anmelden (einmalig)

Die Namen müssen zu `ACCOUNTS` passen:

```sh
sudo docker compose run --rm ente-backup login anna
sudo docker compose run --rm ente-backup login ben
```

Die CLI fragt nach E-Mail, Passwort und gegebenenfalls dem 2FA- bzw. E-Mail-Code. Das Passwort wird nicht
gespeichert, nur eine verschlüsselte Sitzung im Ordner `config`. Der Schlüssel dafür liegt in
`config/vault-key` und muss erhalten bleiben. Den Ordner wie ein Passwort behandeln.

Prüfen:

```sh
sudo docker compose run --rm ente-backup account list
```

### 5. Erste Sicherung und Dauerbetrieb

Die erste Sicherung kann je nach Bibliotheksgröße viele Stunden dauern. Am besten einmal direkt starten:

```sh
sudo docker compose run --rm ente-backup once
```

Danach den Container dauerhaft starten. Er sichert dann jede Woche zum eingestellten Termin:

```sh
sudo docker compose up -d
sudo docker compose logs -f
```

Der Container erscheint danach auch in der UGOS-Docker-App.

## Nützliche Befehle

| Zweck                      | Befehl                                                               |
|----------------------------|----------------------------------------------------------------------|
| Sofort sichern             | `sudo docker compose run --rm ente-backup once`                      |
| Konten anzeigen            | `sudo docker compose run --rm ente-backup account list`              |
| CLI aktualisieren          | `sudo docker compose build --no-cache && sudo docker compose up -d`  |

## Hinweise

- Was ihr in Ente löscht, verschiebt die CLI laut ihrer Hilfe in einen Ordner `Trash` im Export. Er
  erscheint auch in `Alle Fotos`. Wer ältere Stände sicher behalten will, richtet zusätzlich Snapshots
  für den Zielordner ein.

## Den Backup-Ordner weitersichern (z. B. auf eine externe Platte)

Sichert nur den Ordner **`Alle Fotos`** und lasst `.ente-sync` aus. `Alle Fotos` enthält jedes Foto und
Video beider Konten. Den Arbeitsordner kann die CLI jederzeit neu aus Ente herunterladen.

Wegen der Hardlinks gilt:
- **Programme, die Hardlinks oder Inhalte erkennen** (Btrfs-Snapshots, `rsync -H`, restic, Borg, Kopia,
  Duplicacy), speichern jedes Foto nur einmal.
- **Einfache Kopier- oder Sync-Programme** sehen jeden Hardlink als eigene Datei. Ein Foto, das in drei
  Alben liegt, belegt am Ziel dann dreimal Platz. Es geht nichts kaputt, es braucht nur mehr Speicher.
  Wird der ganze Ordner `Ente-Backup` gesichert, kommt der Arbeitsordner noch einmal obendrauf.
- Schlägt die Sicherung eines Kontos fehl, bleibt `Alle Fotos` unverändert. Der nächste Versuch folgt
  zum nächsten Termin, oder ihr startet ihn mit `once` von Hand.

## Lizenz

[MIT](LICENSE)
