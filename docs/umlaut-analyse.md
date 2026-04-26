# Umlaut-Analyse im `claud-dev` Setup

Stand: 2026-04-26

## Ergebnis

Echte deutsche Umlaute sind im Setup grundsaetzlich moeglich, aber im aktuell laufenden Container nicht vollstaendig als deutsches Locale eingerichtet.

Der Ist-Zustand ist:

- Zeichensatzseitig ist UTF-8 aktiv.
- Sprach-/Locale-seitig ist nur `C.UTF-8` aktiv, nicht `de_DE.UTF-8`.
- `tmux` ist vorhanden, aber es gibt keine spezielle `tmux`-Konfiguration fuer Encoding.
- Der Startpfad `Host-Terminal -> docker compose exec -it -> tmux -> Tool` reicht UTF-8 typischerweise korrekt durch, wenn die Host-Seite ebenfalls UTF-8 sauber sendet.

## 1. Welches Locale ist im Container gesetzt?

Pruefung:

```bash
locale
echo "$LANG"
echo "$LC_ALL"
```

Befund im laufenden Container:

```text
LANG=C.UTF-8
LC_ALL=C.UTF-8
```

Details aus `locale`:

```text
LANG=C.UTF-8
LC_CTYPE="C.UTF-8"
...
LC_ALL=C.UTF-8
```

Bewertung:

- Das ist ein UTF-8-faehiges Locale.
- Es ist aber kein deutsches Locale.
- `de_DE.UTF-8` war im Image bisher nicht generiert.

## 2. Welche tmux-Konfiguration existiert?

Gepruefte Dateien:

- `~/.tmux.conf`
- `/etc/tmux.conf`

Befund:

- Es existiert aktuell keine relevante `tmux`-Konfiguration in diesen Dateien.
- `tmux` ist installiert, Version:

```text
tmux 3.3a
```

Zusaetzlicher Befund:

- Der Host-Wrapper startet Tools explizit in `tmux`:
  [`bin/code`](/home/morphiny/claud_docker/bin/code:221)
- Der eigentliche Aufruf ist:
  [`bin/code`](/home/morphiny/claud_docker/bin/code:231)

Das ist nicht per se ein Problem fuer Umlaute. `tmux` transportiert UTF-8 normalerweise korrekt, wenn Ein- und Ausgabekette auf Host-Seite sauber ist.

## 3. Ist UTF-8 im Container aktiv?

Ja.

Pruefungen:

```bash
locale charmap
locale -a
```

Befund:

```text
locale charmap -> UTF-8
locale -a -> C.utf8
```

Bewertung:

- UTF-8 ist aktiv.
- Aber nur das generische `C.utf8`-Locale ist vorhanden.
- `de_DE.UTF-8` fehlt im aktuell gebauten Image.

## 4. Wie wird der Container gestartet?

### `docker-compose.yml`

Datei: [`docker-compose.yml`](/home/morphiny/claud_docker/docker-compose.yml)

Wichtige Punkte:

- `stdin_open: true`
- `tty: true`
- `TERM=${TERM:-xterm-256color}`
- `COLORTERM=${COLORTERM:-truecolor}`

Das ist fuer interaktive UTF-8-Terminals normal und sinnvoll.

### Wrapper-Aufruf

Datei: [`bin/code`](/home/morphiny/claud_docker/bin/code:226)

Der Container wird fuer interaktive Nutzung mit `docker compose exec -it` betreten und startet dann:

```bash
tmux new-session -A -s "$tmux_session" /scripts/run-tool.sh "$tool" "$session_ref"
```

### Tool-Wrapper im Container

Datei: [`scripts/run-tool.sh`](/home/morphiny/claud_docker/scripts/run-tool.sh)

Der Wrapper selbst macht nichts, was Umlaute aktiv blockiert. Er startet nur `claude` oder `codex` in der laufenden TTY-/tmux-Session.

## 5. Gitignore und sonstige Konfigdateien auf Encoding-Hinweise

Geprueft wurden insbesondere:

- [`.gitignore`](/home/morphiny/claud_docker/.gitignore)
- [`data/.gitignore`](/home/morphiny/claud_docker/data/.gitignore)
- [`Dockerfile`](/home/morphiny/claud_docker/Dockerfile)
- [`scripts/entrypoint.sh`](/home/morphiny/claud_docker/scripts/entrypoint.sh)
- [`docker-compose.yml`](/home/morphiny/claud_docker/docker-compose.yml)

Befund:

- Keine Gitignore- oder Editor-Konfiguration enthaelt Encoding-Vorgaben.
- Keine bestehende tmux-Konfiguration erzwingt ein problematisches Encoding.
- Es gab bisher keine Locale-Initialisierung fuer `de_DE.UTF-8`.

## Warum Umlaute trotz aktivem UTF-8 trotzdem nicht ankommen koennen

Selbst wenn UTF-8 im Container aktiv ist, koennen Umlaute unterwegs verloren gehen oder falsch interpretiert werden, wenn die Host-Seite nicht sauber UTF-8 sendet.

Die relevante Kette ist:

1. Das lokale Host-Terminal des Users
2. Ggf. SSH-Client/SSH-Session
3. `docker compose exec -it`
4. `tmux`
5. `claude` oder `codex`

Wenn Schritt 1 bereits keine echten UTF-8-Zeichen sendet oder ein Keyboard-/Terminal-Profil nur ASCII liefert, kommt im Container nie ein echter Umlaut an. Dann sieht man oft genau dieses Verhalten:

- Umlaute werden vermieden
- oder man tippt absichtlich `ae`, `oe`, `ue`
- oder Sonderzeichen erscheinen verfaelscht

Wichtig:

- `C.UTF-8` verhindert viele Encoding-Probleme bereits.
- Es erklaert aber nicht, warum jemand beim Tippen gar keine echten Umlaute senden kann.
- Wenn nach dem Locale-Fix weiterhin keine Umlaute ankommen, liegt die wahrscheinlichste Ursache auf der Host-Seite oder in der Terminal-/SSH-Konfiguration ausserhalb des Containers.

## Umgesetzter Fix

### 1. Deutsches Locale im Image erzeugen

Datei: [`Dockerfile`](/home/morphiny/claud_docker/Dockerfile)

Ergaenzt:

- Paket `locales`
- `locale-gen de_DE.UTF-8`
- `ENV LANG=de_DE.UTF-8`
- `ENV LC_ALL=de_DE.UTF-8`

Hinweis:

- Im aktuell laufenden Container ist `locale-gen` noch nicht verfuegbar.
- Das ist erwartbar, weil der Fix erst nach einem Image-Rebuild wirksam wird.

### 2. Locale beim Containerstart explizit setzen

Datei: [`scripts/entrypoint.sh`](/home/morphiny/claud_docker/scripts/entrypoint.sh)

Ergaenzt:

```bash
export LANG="${LANG:-de_DE.UTF-8}"
export LC_ALL="${LC_ALL:-de_DE.UTF-8}"
```

Damit setzt der Container beim Start das gewuenschte Locale explizit, falls es nicht bereits ueber die Umgebung vorgegeben wurde.

## Empfehlung

### Innerhalb des Repos

1. Container neu bauen:

```bash
docker compose build --no-cache
```

2. Container neu starten:

```bash
docker compose up -d
```

3. Im neuen Container pruefen:

```bash
locale
locale -a | grep de_DE
locale charmap
```

Erwartet:

```text
LANG=de_DE.UTF-8
LC_ALL=de_DE.UTF-8
de_DE.utf8
UTF-8
```

### Falls Umlaute danach immer noch nicht funktionieren

Dann liegt das Problem sehr wahrscheinlich nicht mehr im Container, sondern an der Host-Seite:

- Terminal-Profil oder Terminal-App
- SSH-Client/Remote-Terminal
- Keyboard-Layout
- Eingabemethode des lokalen Systems

Dann sollten auf dem Host geprueft werden:

```bash
locale
echo "$LANG"
printf 'ae oe ue ss AEOEUE\n'
printf 'ae oe ue ss AEOEUE\n' | iconv -f UTF-8 -t UTF-8 >/dev/null && echo OK
```

Sinnvoller Realtest:

- Direkt im Host-Terminal echte Umlaute tippen
- Danach dieselben Zeichen in einer normalen Shell im Container tippen
- Danach innerhalb der `tmux`-Session tippen

Wenn sie bereits vor `tmux` nicht sauber ankommen, ist `tmux` nicht die Ursache.

## Fazit

Die aktuelle Umgebung ist UTF-8-faehig, aber noch nicht auf `de_DE.UTF-8` konfiguriert. Das wurde im Repo jetzt korrigiert.

Der wahrscheinlichste Gesamtbefund ist:

- Ein deutscher Locale-Fix im Container ist sinnvoll und jetzt vorbereitet.
- Wenn echte Umlaute trotzdem nicht eintreffen, liegt die Hauptursache sehr wahrscheinlich auf der Host-Terminalseite und nicht in `tmux` oder im Wrapper selbst.
