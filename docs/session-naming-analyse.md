# Session-Naming-Analyse

Datum: 2026-04-27

## Kurzfazit

Das Hauptproblem ist nicht primär der Container-Rebuild, sondern die Reihenfolge in `run-tool.sh`:

1. Neue Session endet.
2. `session_prompt_name` wird aufgerufen.
3. `session_prompt_name` versucht sofort `session_rename`.
4. Die Session existiert zu diesem Zeitpunkt aber noch nicht in `/data/sessions.json`.
5. `session_rename` schlägt fehl.
6. Danach speichert `session_save` die Session mit leerem `name`.

Dadurch wird der Benutzer trotz vorhandener Historie erneut nach einem Namen gefragt, und es entstehen leicht "versteckte" oder doppelte Session-Einträge.

Zusätzlich gibt es keine Deduplikation über `internal_id`, sondern nur über `id`. Das begünstigt doppelte Einträge für dieselbe Tool-Session.

## 1. `scripts/run-tool.sh`

Relevante Stellen:

- `PRESET_NAME=""` wird initialisiert in [scripts/run-tool.sh](/home/morphiny/claud_docker/scripts/run-tool.sh:27).
- `PRESET_NAME` wird nur gesetzt, wenn ein `SESSION_REF` übergeben wurde, `session_find` aber **keinen** Eintrag findet:
  - `SESSION_JSON="$(session_find "$SESSION_REF" "$TOOL")"` in [scripts/run-tool.sh](/home/morphiny/claud_docker/scripts/run-tool.sh:48)
  - bei Returncode `1`: `PRESET_NAME="$SESSION_REF"` in [scripts/run-tool.sh](/home/morphiny/claud_docker/scripts/run-tool.sh:55)

Das bedeutet:

- `code codex mein-name`:
  - falls `mein-name` als Session gefunden wird: Resume
  - falls nicht gefunden: neue Session, deren gewünschter Name als `PRESET_NAME` vorgemerkt wird
- Ohne Argument bleibt `PRESET_NAME` leer.

`session_prompt_name` wird nur am Ende in `_post_session()` aufgerufen, wenn `PRESET_NAME` leer ist:

- `_post_session()` in [scripts/run-tool.sh](/home/morphiny/claud_docker/scripts/run-tool.sh:210)
- Prompt-Aufruf in [scripts/run-tool.sh](/home/morphiny/claud_docker/scripts/run-tool.sh:213)
- Persistenz erst danach in [scripts/run-tool.sh](/home/morphiny/claud_docker/scripts/run-tool.sh:216)

Wichtig: Der Prompt kommt **vor** `session_save`.

## 2. `scripts/session-manager.sh`

### `session_find`

Implementierung: [scripts/session-manager.sh](/home/morphiny/claud_docker/scripts/session-manager.sh:104)

Verhalten:

- sucht nach exaktem `name`
- oder nach `id` per Prefix-Match
- optional gefiltert nach `tool`
- sucht **nicht** nach `internal_id`

Folge:

- Eine existierende Claude/Codex-Session auf Tool-Ebene reicht nicht aus.
- Resume funktioniert nur, wenn ein passender Wrapper-Eintrag in `sessions.json` existiert und per `name` oder Wrapper-`id` gefunden wird.

### `session_save`

Implementierung: [scripts/session-manager.sh](/home/morphiny/claud_docker/scripts/session-manager.sh:138)

Verhalten:

- Schlüssel ist ausschließlich `id`.
- Wenn `id` existiert: Update
- Wenn `id` nicht existiert: neuer Eintrag
- Bei neuem Eintrag wird `name` immer geschrieben, auch wenn er leer ist:

```jq
.sessions += [{id: $id, name: $name, tool: $tool, internal_id: $iid, workdir: $wd, created_at: $now, last_used_at: $now}]
```

Es gibt keine Prüfung auf:

- doppeltes `internal_id`
- doppeltes `(tool, internal_id)`
- doppeltes `(tool, workdir)`

Damit sind doppelte Einträge logisch möglich, obwohl sie dieselbe echte Tool-Session referenzieren.

### `session_prompt_name`

Implementierung: [scripts/session-manager.sh](/home/morphiny/claud_docker/scripts/session-manager.sh:253)

Verhalten:

- liest von `/dev/tty`
- entfernt Whitespace
- wenn Name eingegeben wurde: `session_rename "$id" "$SESSION_PROMPT_NAME"`

Problem:

- `session_rename` erwartet, dass die Session mit dieser `id` bereits in `sessions.json` existiert
- bei neuen Sessions ist das hier noch **nicht** der Fall
- deshalb schlägt `session_rename` fehl und `SESSION_PROMPT_NAME` wird wieder geleert:

```bash
session_rename "$id" "$SESSION_PROMPT_NAME" 2>/dev/null || SESSION_PROMPT_NAME=""
```

Damit geht der eingegebene Name verloren.

## 3. Aktueller Inhalt von `/data/sessions.json`

Ausgabe von `jq . /data/sessions.json`:

```json
{
  "version": 1,
  "sessions": [
    {
      "id": "224328e0-911d-4588-9097-950edfe09065",
      "name": "hallo",
      "tool": "claude",
      "internal_id": "",
      "workdir": "/home/morphiny",
      "created_at": "2026-04-22T16:16:51Z",
      "last_used_at": "2026-04-22T16:17:22Z"
    },
    {
      "id": "4d35c446-f639-47fd-916c-3de3c579a12d",
      "name": "vibe",
      "tool": "claude",
      "internal_id": "4d35c446-f639-47fd-916c-3de3c579a12d",
      "workdir": "/home/morphiny/claud_docker",
      "created_at": "2026-04-26T18:23:39Z",
      "last_used_at": "2026-04-27T01:12:44Z"
    }
  ]
}
```

Auffälligkeiten:

- aktuell sind nur `claude`-Sessions im Index
- der Eintrag `hallo` hat `internal_id: ""`
- ein solcher Eintrag kann nicht sauber per Tool-Resume wiederaufgenommen werden, weil die Referenz zur echten Tool-Session fehlt

Zusätzlich existieren in `~/.codex/state_5.sqlite` mehrere Codex-Threads für denselben `cwd` `/home/morphiny/claud_docker`, also Tool-Historie außerhalb von `sessions.json`.

## 4. Warum bekommt eine neue Session nach Rebuild keinen Namen automatisch?

Es gibt dafür mehrere Ursachen.

### A. Kein automatisches Naming aus bestehender Historie

Nach einem Rebuild bleiben laut [docker-compose.yml](/home/morphiny/claud_docker/docker-compose.yml:29) sowohl `./data/codex` als auch `./data` gemountet. Der Rebuild allein löscht diese Daten also nicht.

Aber:

- `run-tool.sh` leitet **keinen** Namen automatisch aus `workdir`, `internal_id` oder bestehenden Tool-Threads ab
- automatische Namensvergabe gibt es nur über `PRESET_NAME`
- `PRESET_NAME` wird nur gesetzt, wenn der Benutzer einen nicht gefundenen Session-Ref mitgibt

Ohne explizites Argument gibt es also nie einen automatischen Namen.

### B. Prompt-Logik ist bei neuen Sessions defekt

Wenn kein `PRESET_NAME` existiert, kommt der Prompt. Der eingegebene Name wird aber bei einer neuen Session verworfen, weil `session_rename` vor `session_save` läuft.

Das ist der direkte Grund, warum eine neue Session trotz Namenseingabe ohne Namen gespeichert werden kann.

### C. Wrapper-Resume hängt nicht an `internal_id`

`session_find` sucht nur nach:

- `name`
- Wrapper-`id`-Prefix

nicht aber nach:

- `internal_id`

Wenn `sessions.json` nach einem früheren Fehler leer oder unvollständig ist, helfen vorhandene Codex/Claude-Sessiondaten allein nicht. Dann wird nicht resumed, sondern eine neue Wrapper-Session angelegt oder der Benutzer erneut gefragt.

### D. Unsichtbare leere Namen

`session_save` speichert bei neuen Sessions `name: ""`.

`session_list` rendert aber `(.name // .id)` und überspringt leere erste Spalten:

- Ausgabeaufbereitung in [scripts/session-manager.sh](/home/morphiny/claud_docker/scripts/session-manager.sh:67)
- Skip leerer Namen in [scripts/session-manager.sh](/home/morphiny/claud_docker/scripts/session-manager.sh:87)

In `jq` ersetzt `//` nur `null`, nicht den leeren String. Folge:

- Session mit `name: ""` zeigt nicht auf `id` zurück
- sie wird in der Listenausgabe faktisch versteckt

Das erklärt, warum vorhandene Sessions "weg" wirken können, obwohl sie in `sessions.json` existieren.

## 5. Gibt es Race Conditions oder Locking-Probleme beim Session-Save?

### Positiv

`session_save`, `session_rename` und `session_delete` verwenden `flock` auf `"$SESSIONS_LOCK"`:

- `session_save`: [scripts/session-manager.sh](/home/morphiny/claud_docker/scripts/session-manager.sh:145)
- `session_rename`: [scripts/session-manager.sh](/home/morphiny/claud_docker/scripts/session-manager.sh:187)
- `session_delete`: [scripts/session-manager.sh](/home/morphiny/claud_docker/scripts/session-manager.sh:240)

Die eigentlichen JSON-Schreibvorgänge laufen per `atomic_write_file`, also Temp-Datei plus `mv`. Das ist grundsätzlich solide gegen teilweise geschriebene Dateien.

Für parallele Schreibzugriffe auf **dieselbe JSON-Datei** ist das Design im Wesentlichen korrekt.

### Reale Schwächen

1. `_ensure_sessions_file()` läuft ohne Lock.

Das ist meist unkritisch, weil nur Skeleton/Repair geschrieben wird. Trotzdem könnte ein paralleler Prozess ein gerade als "invalid" betrachtetes File zurücksetzen. Das ist eher ein Randrisiko als der Hauptfehler.

2. Kein Locking um Tool-seitige Session-Erkennung.

`_discover_codex_internal_id()` liest nach Tool-Ende einfach den neuesten Thread für `cwd`:

```sql
SELECT id FROM threads WHERE cwd = '${safe_wd}'
ORDER BY COALESCE(updated_at_ms, updated_at * 1000) DESC LIMIT 1
```

Wenn mehrere Codex-Sessions im selben `cwd` fast gleichzeitig entstehen, kann die falsche `internal_id` übernommen werden.

3. Keine Deduplikation über `internal_id`.

Selbst mit korrektem Locking können doppelte Sessions entstehen, weil die semantische Identität nicht geschützt ist. Das System serialisiert Writes, erkennt aber nicht, dass zwei Einträge dieselbe echte Tool-Session meinen.

## Warum doppelte Sessions unter verschiedenen Namen plausibel sind

Die wahrscheinlichsten Pfade:

1. Eine neue Session wird wegen der defekten Prompt-Reihenfolge namenlos gespeichert.
2. Diese Session ist in der Listenausgabe unsichtbar.
3. Später wird erneut mit ähnlichem Kontext gearbeitet und ein neuer Eintrag angelegt oder manuell benannt.
4. Da keine Deduplikation über `internal_id` existiert, können beide Einträge parallel bestehen.

Weitere Variante:

1. `sessions.json` verliert einen Eintrag oder ist unvollständig.
2. Die Tool-Historie in `~/.codex` oder `~/.claude` existiert aber noch.
3. Der Wrapper findet die frühere Session nicht per `session_find`.
4. Beim nächsten Lauf wird ein neuer Wrapper-Eintrag für dieselbe reale Tool-Session angelegt.

## Bewertung der eigentlichen Ursache

Der Rebuild ist wahrscheinlich nur der Auslöser, nicht die Wurzel.

Die Wurzelprobleme sind:

1. falsche Reihenfolge `session_prompt_name` vor `session_save`
2. `session_prompt_name` benutzt `session_rename` für noch nicht gespeicherte Sessions
3. neue Sessions werden mit `name: ""` gespeichert
4. `session_list` versteckt solche leeren Namen
5. keine Deduplikation über `internal_id`
6. `session_find` ignoriert `internal_id`

## Konkrete Antwort auf die fünf Fragen

1. `PRESET_NAME` wird nur gesetzt, wenn ein übergebener `SESSION_REF` nicht gefunden wird. `session_prompt_name` wird nur am Ende aufgerufen, wenn `PRESET_NAME` leer ist.
2. `session_find` sucht nur nach `name` oder Wrapper-`id`-Prefix; `session_save` dedupliziert nur über `id`; `session_prompt_name` versucht ein Rename vor dem ersten Save und verliert dadurch den Namen neuer Sessions.
3. In `/data/sessions.json` liegen aktuell zwei `claude`-Sessions, davon eine mit leerer `internal_id`. Es gibt keine `codex`-Einträge im Wrapper-Index, obwohl Codex-Historie im persistenten `data/codex` vorhanden ist.
4. Eine neue Session bekommt nach Rebuild keinen Namen automatisch, weil es keine Auto-Namenslogik aus `workdir`/`internal_id` gibt und weil die Prompt-Logik für neue Sessions den eingegebenen Namen vor dem Save verwirft.
5. Das Datei-Locking für JSON-Schreibzugriffe ist grundsätzlich ok. Die größeren Probleme sind semantisch: falsche Reihenfolge, fehlende Deduplikation über `internal_id`, mögliche Fehlzuordnung bei `_discover_codex_internal_id()` im selben `cwd`.
