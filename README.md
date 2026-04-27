# c0d3

`c0d3` ist ein Docker-basiertes Development-Environment, das Claude Code von Anthropic und Codex von OpenAI in einer gemeinsamen, persistenten Arbeitsumgebung zusammenführt. Das Projekt ist für Entwicklungs-Workflows gedacht, bei denen interaktive Sessions über mehrere Maschinen hinweg erhalten bleiben und Claude als Architekt Aufgaben an headless laufende Codex-Tasks delegieren kann.

Die Umgebung kapselt Tooling, Auth-Konfiguration, Session-Verwaltung und Task-Orchestrierung in einem reproduzierbaren Container. Dadurch bleibt der Arbeitszustand erhalten, auch wenn du den Rechner wechselst oder SSH-Verbindungen abbrechen.

## 1. Kurze Beschreibung

`c0d3` stellt einen dauerhaft laufenden Docker-Container bereit, in dem sowohl `claude` als auch `codex` installiert sind. Ein Host-Wrapper namens `code` startet neue Sessions, setzt bestehende Sessions fort und verwaltet delegierte Tasks.

Typische Einsatzbereiche:

- Gemeinsame Nutzung einer standardisierten AI-Entwicklungsumgebung auf mehreren Maschinen
- Persistente Claude- und Codex-Sessions mit Wiederaufnahme per Name oder ID
- Delegation von Implementierungsarbeit an Codex, während Claude Planung, Review und Iteration übernimmt
- Nutzung eines synchronisierten `data/`-Verzeichnisses für Sessions, Auth-Daten und Task-Artefakte

## 2. Voraussetzungen

Für die Nutzung werden folgende Komponenten benötigt:

- Docker
- Docker Compose
  entweder `docker compose` oder `docker-compose`
- Git
- Bash oder Zsh
- Netzwerkzugriff für Image-Build, npm-Paketinstallation und die Nutzung von Claude/Codex

Optional, aber empfohlen:

- Ein privates Git-Repository für das synchronisierte `data/`-Verzeichnis
- API-Keys oder alternative Endpunkte für Anthropic und OpenAI, falls du nicht ausschließlich mit lokaler/abonierter Authentifizierung arbeiten willst

Prüfen der wichtigsten Voraussetzungen:

```bash
docker --version
docker compose version
git --version
```

## 3. Installation

Die Initialisierung erfolgt über `install.sh` und ist pro Maschine genau einmal vorgesehen.

```bash
bash ./install.sh
```

Der Installer führt dabei folgende Schritte aus:

1. Erzeugt `.env` aus `.env.example`, falls noch keine `.env` existiert.
2. Erzeugt `config/settings.yml`, falls noch keine Konfigurationsdatei vorhanden ist.
3. Schreibt maschinenspezifische Werte in `.env`:
   `HOST_UID`, `HOST_GID` und `HOST_HOME`.
4. Richtet `data/` ein:
   Wenn `DATA_REPO_URL` gesetzt ist, wird das private Daten-Repository geklont oder aktualisiert. Andernfalls wird eine lokale Verzeichnisstruktur angelegt.
5. Initialisiert bei Bedarf `data/sessions.json`.
6. Fügt `bin/` zur Shell-`PATH`-Konfiguration hinzu.
7. Setzt Ausführungsrechte für Wrapper und Skripte.
8. Bietet optional direkt den Build des Docker-Images an.

Nach erfolgreicher Installation ist meist ein neuer Shell-Prozess nötig oder ein erneutes Laden der Shell-Konfiguration:

```bash
source ~/.bashrc
```

oder bei Zsh:

```bash
source ~/.zshrc
```

Danach kann die erste Session gestartet werden:

```bash
code claude
```

## 4. Grundlegende Nutzung

### Sessions anzeigen

```bash
code ls
code ls claude
code ls codex
```

`code ls` liest den Session-Index aus `data/sessions.json` und zeigt gespeicherte Sessions nach letzter Nutzung sortiert an.

### Neue Claude-Session starten

```bash
code claude
```

Optional kann die Authentifizierungsart für Claude beim Start überschrieben werden:

```bash
code claude --useApi
code claude --useAbo
```

### Neue Codex-Session starten

```bash
code codex
```

### Session fortsetzen

Sessions lassen sich per Name oder ID wieder aufnehmen:

```bash
code claude my-feature
code codex my-feature
code codex 019d9c59
```

Wenn ein übergebener Name noch nicht existiert, startet `code` eine neue Session mit diesem Namen als Voreinstellung.

### Session-Namen und Persistenz

Beim Beenden einer interaktiven Session fragt das System nach einem optionalen Namen. Dieser wird im Session-Index gespeichert und kann später auf jeder Maschine verwendet werden, die dasselbe `data/`-Verzeichnis nutzt.

Wichtige Eigenschaften des Session-Systems:

- Der Container läuft persistent im Hintergrund mit `restart: unless-stopped`
- Interaktive Tools laufen in `tmux`, damit Sessions SSH-Abbrüche überleben
- Das aktuelle Host-Arbeitsverzeichnis wird im Container am gleichen absoluten Pfad verfügbar gemacht
- Dateien, die im Container entstehen, werden über UID/GID-Mapping dem Host-Benutzer zugeordnet

### Session löschen

```bash
code rm my-feature
```

Das entfernt nur den Eintrag aus `sessions.json`, nicht die eigentlichen Verlaufsdaten der Tools.

## 5. Konfiguration

### `config/settings.yml`

Die zentrale Wrapper-Konfiguration liegt in [`config/settings.yml`](config/settings.yml).

Aktuell sind drei Bereiche relevant:

- `defaults.claude`
- `defaults.codex`
- `orchestration`

Beispielhafte Standardstruktur:

```yaml
version: 1

defaults:
  claude:
    auth_mode: abo
    disable_permissions: true
    common_args: []
    abo_args: []
    api_args: []

  codex:
    disable_sandbox: true
    sandbox_mode: workspace-write
    approval_policy: on-request
    common_args: []

orchestration:
  default_tool: codex
  tasks_dir: /data/tasks
  task_timeout_seconds: 3600
```

Wichtige Optionen:

- `defaults.claude.auth_mode`
  steuert, ob Claude im Abo-Modus (`abo`) oder mit API-Key (`api`) gestartet wird
- `defaults.claude.disable_permissions`
  fügt `--dangerously-skip-permissions` hinzu
- `defaults.codex.disable_sandbox`
  aktiviert den uneingeschränkten Modus von Codex
- `defaults.codex.sandbox_mode`
  wird verwendet, wenn die Sandbox nicht komplett deaktiviert ist
- `defaults.codex.approval_policy`
  wird für interaktive Codex-Starts gesetzt, wenn Sandbox aktiv bleibt
- `orchestration.tasks_dir`
  definiert das Verzeichnis für Task-Metadaten, Specs und Outputs

### `.env`

Die Umgebungsvariablen liegen in [`.env.example`](.env.example) als Vorlage und lokal in `.env`.

Wichtige Variablen:

```bash
ANTHROPIC_API_KEY=
ANTHROPIC_BASE_URL=
OPENAI_API_KEY=
OPENAI_BASE_URL=
HOST_UID=
HOST_GID=
HOST_HOME=
DATA_REPO_URL=
```

Bedeutung:

- `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`
  optionale API-Zugänge für Claude und Codex
- `ANTHROPIC_BASE_URL`, `OPENAI_BASE_URL`
  optionale alternative API-Endpunkte
- `HOST_UID`, `HOST_GID`, `HOST_HOME`
  werden von `install.sh` gesetzt und sollten nicht manuell verändert werden
- `DATA_REPO_URL`
  optionales privates Git-Repository für maschinenübergreifende Synchronisation von `data/`

## 6. Orchestrierung

Die Orchestrierung ist auf das Zusammenspiel von Claude und Codex ausgelegt:

- Claude plant, strukturiert und formuliert eine konkrete Task-Spezifikation
- Codex führt diese Aufgabe headless aus
- Ergebnisse, Logs und Status werden im Task-Verzeichnis persistiert
- Claude kann anschließend Review, Folgeaufträge und Korrekturen anstoßen

Die technische Grundlage dafür liegt vor allem in:

- [`scripts/task-manager.sh`](scripts/task-manager.sh)
- [`scripts/run-headless.sh`](scripts/run-headless.sh)
- [`docs/orchestration-impl-spec.md`](docs/orchestration-impl-spec.md)

### Task anlegen

Eine Task besteht aus:

- `spec.md`
  Aufgabenbeschreibung für das ausführende Tool
- `metadata.json`
  Status, Tool, Workdir, Zeitstempel, Exit-Code
- `output.md`
  kombinierte Ausgabe des headless Runs

Task-Erstellung über den Host-Wrapper:

```bash
code task create auth-impl "Implementiere JWT-Auth in src/auth.ts"
```

Alternativ mit Spezifikationsdatei:

```bash
code task create auth-impl ./specs/auth-impl.md
```

### Task ausführen

```bash
code task run auth-impl
```

Wichtig: `code task run` startet den Task standardmäßig headless im Hintergrund. Der Host-Wrapper verbindet sich zwar interaktiv mit dem Container, aber die eigentliche Task-Ausführung ist asynchron ausgelegt. Status und Ergebnis werden danach über die Task-Kommandos geprüft.

### Task-Status und Output prüfen

```bash
code task list
code task list --status pending
code task status auth-impl
code task output auth-impl
code task delete auth-impl
```

Task-Statuswerte:

- `pending`
- `running`
- `done`
- `failed`

### Direkte Nutzung im Container

Innerhalb des Containers kann der Task-Manager auch direkt gesourct oder aufgerufen werden. Das ist vor allem für Claude-internes Delegieren relevant:

```bash
source /scripts/task-manager.sh

task_create "auth-impl" "Implementiere JWT-Auth in src/auth.ts" \
  --tool codex \
  --workdir /home/user/projekt

task_run "auth-impl"
task_output "auth-impl"
```

Headless-Ausführung erfolgt über `scripts/run-headless.sh`. Für Codex wird dabei `codex exec` verwendet; wenn eine Session-ID vorhanden ist, kann eine bestehende Codex-Session wiederverwendet werden.

### Session-Reuse und parallele Tasks

Damit Claude und Codex wissen wie sie miteinander arbeiten, liest Claude beim Start automatisch `CLAUDE.md` im Projektroot — dort ist der komplette Orchestrierungs-Workflow dokumentiert.

Codex-Sessions werden pro Workdir automatisch wiederverwendet: `task_create` sucht beim Anlegen eines neuen Tasks nach einer bestehenden Codex-Session für dasselbe Verzeichnis und hängt die `codex_session_id` an den Task. Parallele Tasks die dasselbe Workdir teilen landen so in derselben Codex-Session und müssen den Kontext nicht neu aufbauen. Für echte Parallelität über mehrere Verzeichnisse hinweg kann `--workdir` pro Task unterschiedlich gesetzt werden — jedes Workdir bekommt dann seine eigene Session-Instanz.

### Empfehlung für gute Task-Spezifikationen

- Nenne konkrete Dateipfade
- Beschreibe Anforderungen explizit statt allgemein
- Verweise auf bestehende Patterns im Projekt
- Füge bei Fehlerbehebungen exakte Fehlermeldungen hinzu
- Halte Tasks fachlich eng abgegrenzt

## 7. Multi-Machine Setup

Das Projekt ist darauf ausgelegt, den Zustand des Development-Environments zwischen mehreren Maschinen zu synchronisieren. Grundlage dafür ist das `data/`-Verzeichnis.

Dieses Verzeichnis enthält unter anderem:

- `data/claude`
- `data/codex`
- `data/npm-global`
- `data/pip-user`
- `data/tasks`
- `data/sessions.json`

Wenn in `.env` `DATA_REPO_URL` gesetzt ist, klont `install.sh` dieses Repository nach `data/`. Danach kann der Zustand zwischen Maschinen synchronisiert werden.

Status prüfen:

```bash
./scripts/sync-data.sh status
```

Änderungen holen:

```bash
./scripts/sync-data.sh pull
```

Änderungen committen und pushen:

```bash
./scripts/sync-data.sh push
```

Der Sync-Mechanismus basiert auf Git und ist bewusst einfach gehalten:

- `pull` führt `git pull --ff-only` in `data/` aus
- `push` staged alle Änderungen, erstellt bei Bedarf einen Commit mit Zeitstempel und pusht danach

Damit lassen sich Sessions, Auth-Daten, installierte User-Pakete und Task-Artefakte zwischen Maschinen transportieren. Vor paralleler Arbeit auf mehreren Hosts sollte `data/` regelmäßig gepullt und gepusht werden.

## 8. Projektstruktur

Die wichtigsten Dateien und Verzeichnisse im Überblick:

- [`CLAUDE.md`](CLAUDE.md)
  Kontextdatei für Claude innerhalb des Containers; beschreibt Session-System, Pfade und Delegations-Workflow
- [`docker-compose.yml`](docker-compose.yml)
  definiert den persistenten `claud-dev`-Container, Volumes, Umgebungsvariablen und Host-Mounts
- [`Dockerfile`](Dockerfile)
  baut das Image auf Basis von `node:22-slim` und installiert Claude Code, Codex sowie Hilfstools wie `git`, `jq`, `yq`, `sqlite3`, `tmux` und `python3`
- [`install.sh`](install.sh)
  Einmal-Setup pro Maschine
- [`bin/code`](bin/code)
  Host-seitiger Einstiegspunkt für Sessions und Tasks
- [`config/settings.yml`](config/settings.yml)
  Konfiguration für Claude, Codex und Orchestrierung
- [`scripts/run-tool.sh`](scripts/run-tool.sh)
  startet oder resümiert interaktive Claude- und Codex-Sessions im Container
- [`scripts/session-manager.sh`](scripts/session-manager.sh)
  verwaltet `data/sessions.json` inklusive Suchen, Speichern, Benennen und Löschen
- [`scripts/task-manager.sh`](scripts/task-manager.sh)
  verwaltet delegierte Tasks und deren Status
- [`scripts/run-headless.sh`](scripts/run-headless.sh)
  führt Claude oder Codex nicht-interaktiv anhand einer Spec-Datei aus
- [`scripts/sync-data.sh`](scripts/sync-data.sh)
  synchronisiert das private `data/`-Repository zwischen Maschinen
- [`docs/orchestration-impl-spec.md`](docs/orchestration-impl-spec.md)
  Implementierungsspezifikation des Claude→Codex-Orchestrierungssystems
- [`.env.example`](.env.example)
  Vorlage für lokale Umgebungsvariablen

## Schnellstart

```bash
bash ./install.sh
source ~/.bashrc
code claude
```

Für einen typischen Orchestrierungs-Workflow:

```bash
code task create refactor-api "Refaktoriere die API-Validierung in src/api.ts"
code task run refactor-api
code task status refactor-api
code task output refactor-api
```
