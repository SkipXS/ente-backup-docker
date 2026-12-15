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
- **EXPORT_JOBS:** wie viele Dateien gleichzeitig geladen werden (Standard 16). Ein höherer Wert, z. B.
  32, kann die erste Sicherung beschleunigen, wenn die Leitung nicht ausgelastet ist. Er kann aber auch
  mehr `retrying`-Meldungen bringen. Für die wöchentlichen Sicherungen spielt der Wert kaum eine Rolle.

### 3. Image bauen und Container starten

**Docker-App:** *Projekt → Erstellen*, als Pfad den Ordner aus Schritt 1 wählen und die
`docker-compose.yaml` übernehmen. Das Projekt starten.

**Oder per SSH:**

```sh
cd /volume1/docker/ente-backup
sudo docker compose up -d --build
```

Beim Bauen wird die neueste offizielle Ente CLI heruntergeladen und per Prüfsumme kontrolliert. Der
Container läuft danach und wartet auf seinen Termin. Solange kein Konto angemeldet ist, passiert nichts.

### 4. Konten anmelden (einmalig)

Die Namen müssen genau zu `ACCOUNTS` passen. Die CLI fragt nach E-Mail, Passwort und gegebenenfalls dem
2FA- bzw. E-Mail-Code.

**Variante A: Terminal in der Docker-App (ohne SSH)**

1. In der Docker-App unter *Container* den Container `ente-backup` öffnen.
2. Zum Reiter **Terminal** wechseln.
3. Auf **Hinzufügen** klicken und `/bin/bash` wählen bzw. eintragen.
4. In der Konsole für jedes Konto eingeben:

   ```sh
   /entrypoint.sh login anna
   /entrypoint.sh login ben
   ```

5. Prüfen, ob beide Konten angemeldet sind:

   ```sh
   /entrypoint.sh account list
   ```

Wichtig: Immer über `/entrypoint.sh` aufrufen und nicht direkt `ente ...`. Nur so läuft die CLI mit
dem richtigen Benutzer und dem Vault-Schlüssel.

**Variante B: per SSH**

```sh
sudo docker exec -it ente-backup /entrypoint.sh login anna
sudo docker exec -it ente-backup /entrypoint.sh login ben
sudo docker exec -it ente-backup /entrypoint.sh account list
```

Das Passwort wird nicht gespeichert, nur eine verschlüsselte Sitzung im Ordner `config`. Der Schlüssel
dafür liegt in `config/vault-key` und muss erhalten bleiben. Den Ordner wie ein Passwort behandeln.

### 5. Erste Sicherung

Die erste Sicherung kann je nach Bibliotheksgröße viele Stunden dauern. Damit ihr nicht bis zum ersten
Termin warten müsst, könnt ihr sie sofort starten:

**Variante A: Terminal in der Docker-App (ohne SSH)**

Im Reiter **Terminal** des Containers eingeben:

```sh
setsid nohup /entrypoint.sh once > /proc/1/fd/1 2>&1 &
```

Die Sicherung läuft dann im Hintergrund weiter, auch wenn das Terminal-Fenster geschlossen wird. Ihre
Ausgaben erscheinen im Reiter **Protokoll**. Ein einfaches `/entrypoint.sh once` ohne den Zusatz würde
beim Schließen des Fensters abbrechen.

Alternativ: in der `docker-compose.yaml` vorübergehend `RUN_ON_START: "true"` setzen, den Container neu
starten und danach wieder `"false"` setzen.

**Variante B: per SSH**, läuft im Hintergrund weiter:

```sh
sudo docker exec -d ente-backup /entrypoint.sh once
```

Den Fortschritt seht ihr dabei am wachsenden Ordner `.ente-sync/<name>/`. Am Ende entsteht `Alle Fotos`.

Danach sichert der Container automatisch jede Woche zum eingestellten Termin.

## Nützliche Befehle

| Zweck                 | Terminal in der Docker-App            | per SSH                                                             |
|-----------------------|---------------------------------------|---------------------------------------------------------------------|
| Konto anmelden        | `/entrypoint.sh login <name>`         | `sudo docker exec -it ente-backup /entrypoint.sh login <name>`      |
| Konten anzeigen       | `/entrypoint.sh account list`         | `sudo docker exec -it ente-backup /entrypoint.sh account list`      |
| Sofort sichern        | `setsid nohup /entrypoint.sh once > /proc/1/fd/1 2>&1 &` | `sudo docker exec -d ente-backup /entrypoint.sh once`               |
| CLI aktualisieren     | Projekt neu bauen und starten         | `sudo docker compose build --no-cache && sudo docker compose up -d` |

## Hinweise

- Was ihr in Ente löscht, verschiebt die CLI laut ihrer Hilfe in einen Ordner `Trash` im Export. Er
  erscheint auch in `Alle Fotos`. Wer ältere Stände sicher behalten will, richtet zusätzlich Snapshots
  für den Zielordner ein.

## Den Backup-Ordner weitersichern (z. B. auf eine externe Platte)

Sichert nur den Ordner **`Alle Fotos`** und lasst `.ente-sync` aus. `Alle Fotos` enthält jedes Foto und
Video beider Konten. Den Arbeitsordner kann die CLI jederzeit neu aus Ente herunterladen.

Die Metadaten-Dateien der CLI (`<Album>/metadata/*.json` mit Aufnahmedatum, Ort, Beschreibung usw.
aus Ente) liegen nur im Arbeitsordner, nicht in `Alle Fotos`. Wer sie extern mitsichern will, z. B. für
einen späteren Umzug in eine andere Fotoverwaltung, sichert `.ente-sync` zusätzlich.

Wegen der Hardlinks gilt:
- **Programme, die Hardlinks oder Inhalte erkennen** (Btrfs-Snapshots, `rsync -H`, restic, Borg, Kopia,
  Duplicacy), speichern jedes Foto nur einmal.
- **Einfache Kopier- oder Sync-Programme** sehen jeden Hardlink als eigene Datei. Ein Foto, das in drei
  Alben liegt, belegt am Ziel dann dreimal Platz. Es geht nichts kaputt, es braucht nur mehr Speicher.
  Wird der ganze Ordner `Ente-Backup` gesichert, kommt der Arbeitsordner noch einmal obendrauf.
- Schlagen einzelne Dateien fehl (z. B. `operation timed out` bei großen Videos), wird `Alle Fotos`
  trotzdem mit allem aufgebaut, was angekommen ist. Das Protokoll meldet dann `Sicherung UNVOLLSTAENDIG`.
  Die fehlenden Dateien werden beim nächsten Termin nachgeladen, oder ihr startet die Sicherung mit
  `once` von Hand. Ist noch gar nichts exportiert, z. B. weil kein Konto angemeldet ist, bleibt
  `Alle Fotos` unverändert.

## Lizenz

[MIT](LICENSE)
