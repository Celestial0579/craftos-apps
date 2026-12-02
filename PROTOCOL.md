# Enterprise-Infrastruktur-Suite – Protokoll- & Schnittstellenspezifikation (`PROTOCOL.md`)

Dieses Dokument definiert die Architektur, die gemeinsamen Transport- und Framing-Konventionen sowie die Protokolle für alle vier Module der Enterprise-Infrastruktur-Suite auf Basis von **CC: Tweaked (CraftOS 1.9)** und dem bestehenden **`ipstack.lua`**.

---

## 1. Gemeinsame Grundlagen & CC:Tweaked-Rahmenbedingungen

### 1.1 Transport & Multiplexing (Modem-Kanallimit)
- Alle Netzwerkdienste nutzen ausschließlich den bestehenden Layer-3/4-Stack (`ipstack.lua`).
- `ipstack.lua` belegt pro Modem genau **einen** Kanal (`S.KANAL = 6500`). Alle neuen Dienste multiplexen über IPv4 + **TCP-Ports** – es werden keine zusätzlichen Modem-Kanäle geöffnet.
- Auf Desktop-Computern läuft `ipstack.lua` genau einmal als gemeinsamer Dienst (`_G.__ipstack` via `ip.dienst()` + `ip.netzSchleife`). Alle Hintergrund-Daemons und Desktop-Apps teilen sich diese Instanz.

### 1.2 DNS-Namen, Record-Typen & Standard-Ports
`dnsserver.lua` und `ipstack.lua` unterstützen abwärtskompatibel typisierte DNS-Records (**`A`**, **`CNAME`**, **`MX`**, **`SRV`**, **`TXT`**):
- **`A`**: Hostname → IPv4-Adresse (Standard bei `ip.aufloesen(name)`). CNAME-Ketten werden automatisch aufgelöst (max. Tiefe 5).
- **`CNAME`**: Alias → Ziel-Hostname.
- **`MX`**: Mail-Routing für Domains (`{ pref = 10, host = "mail.ad.local" }`). `mailserver.lua` trägt zusätzlich zu seinem `A`-Record einen `MX`-Record ein und stellt fremde Domains über deren `MX` zu (mit Fallback auf `A`). `mail.lua` fragt `MX` nur ab, wenn im Konto als Server die Domain der eigenen Adresse steht (Standard beim Einrichten); ein anderer Name oder eine IP wird direkt verbunden. Grund: `MX`-Einträge kann jeder Rechner ohne Anmeldung anlegen – für einen Hostnamen ohne `MX` (z. B. `mail.ad.local`) könnte ein Fremder einen eintragen und bekäme bei POP3/SMTP-AUTH den Konto-Hash, der wie ein Passwort wirkt.
- **`SRV`**: Dienst-Erkennung (`_ldap._tcp.ad.local`, `_smb._tcp.ad.local`, `_ai._tcp.ad.local` → `{ prio, weight, port, target }`).
- **`TXT`**: Text-Metadaten (z. B. SPF/Domain-Hinweise).

Für produktive Infrastruktur-Server empfiehlt sich zusätzlich das Pinning in `/etc/dns_fest` (z. B. `dc.ad.local A 10.1.0.10`), um First-Come-First-Served-Hijacking bei Server-Neustarts auszuschließen.

| Dienst | Standard-DNS-Name | SRV-Record | TCP-Port | Konfigurationsdatei |
|---|---|---|---|---|
| Domain Controller (`ad_dc`) | `dc.ad.local` | `_ldap._tcp.ad.local` | `389` | `/etc/ad_dc.cfg` |
| SMB-Fileserver (`smb_server`) | `smb.ad.local` | `_smb._tcp.ad.local` | `445` | `/etc/smb_server.cfg` |
| AI-Gateway (`ai_gateway`) | `ai.ad.local` | `_ai._tcp.ad.local` | `8080` | `/etc/ai_gateway.cfg` |

Client-Konfiguration liegt getrennt unter `/etc/ad.cfg`, `/etc/smb.cfg`, `/etc/ai.cfg` (jeweils mit Fallback auf SRV-/Standard-DNS-Namen).
Für den `require`-Pfad ergänzen alle Enterprise-Module (sowie `update.lua`) `package.path` um `/Apps/?.lua`, damit Bibliotheken auch außerhalb von `/Apps` gefunden werden.

### 1.3 Nachrichten-Framing (NDJSON über TCP)
`ipstack.lua` segmentiert TCP-Payloads automatisch auf `S.MTU = 512` Bytes und stellt `sock:senden(text)` sowie `sock:zeile(timeout)` bereit.

- **Format:** Jede Nachricht ist eine einzeilige JSON-Zeile (`textutils.serializeJSON(tbl)` + `"\n"`).
- **Anfrage-Umschlag:**
  ```json
  { "id": 1, "op": "operation_name", "token": "<optional_sso_token>", "...": "..." }
  ```
- **Antwort-Umschlag:**
  ```json
  { "id": 1, "ok": true, "...": "..." }
  ```
  Im Fehlerfall:
  ```json
  { "id": 1, "ok": false, "code": "ERR_AUTH", "err": "Menschenlesbare Beschreibung" }
  ```
- **Standard-Fehlercodes:**
  - `ERR_BAD_REQUEST` – Ungültiges JSON oder fehlende Pflichtfelder
  - `ERR_AUTH` – Authentifizierung fehlgeschlagen oder Token ungültig/abgelaufen
  - `ERR_FORBIDDEN` – Fehlende Berechtigung (ACL / Rolle)
  - `ERR_NOT_FOUND` – Objekt, Pfad oder Handle existiert nicht
  - `ERR_LOCKED` – Datei durch anderen Client gesperrt
  - `ERR_EXISTS` – Ziel existiert bereits
  - `ERR_RATE_LIMIT` – Rate-Limit überschritten
  - `ERR_INTERNAL` – Interner Serverfehler

### 1.4 Kooperatives Yielding & Event-Koexistenz
- **Kein `Too long without yielding`:** `ent_krypto.lua` (SHA-256, HMAC-SHA256, Key-Stretching) und Chunk-Schleifen rufen regelmäßig eine Yield-Funktion auf (`os.queueEvent("ent_yield"); os.pullEvent("ent_yield")`), z. B. alle 8–16 Hash-Runden.
- **Event-Koexistenz:** Daemons unter `desktop.lua` laufen über `starteDienst(...)` und erhalten Events über `anAlle(e)`. Sie dürfen niemals fremde Events verwerfen oder blockierende `os.pullEvent()`-Schleifen ohne Filter/Timeout fahren, die andere Coroutines aushungern.

---

## 2. Krypto-Basis (`ent_krypto.lua`)

Reine Lua-Implementierung (kompatibel mit CraftOS `bit32`) ohne externe Abhängigkeiten:
- `sha256(data, yieldEvery)` → 64-Zeichen-Hex-Digest
- `hmacSha256(key, msg)` → 64-Zeichen-Hex-MAC
- `kdf(secret, salt, iterations)` → gestreckter 64-Zeichen-Hex-Schlüssel (Standard: `200` Iterationen mit Yield alle `16` Runden)
- `randomHex(bytes)` → sicherer Zufall des Cryptographic Accelerators, falls angeschlossen; sonst ein verketteter Pool aus `os.epoch("utc")`, `os.clock()`, `math.random()`, `os.getComputerID()` (durch `sha256` gemischt, **nicht kryptografisch sicher** – Server mit Accelerator ausstatten)
- `constEq(a, b)` → Konstantzeit-Vergleich für Hashes/MACs/Tokens
- `xorCrypt(data, keyHex)` → Stream-Verschlüsselung (Keystream aus `sha256(keyHex .. ":" .. blockIdx)`)

---

## 3. Modul 1: Domain Controller & AD-Client (`ad_dc`, `ad_client`, `ad_admin`)

### 3.1 Verzeichnisstruktur (`/var/ad/db.dat`)
Persistiert auf dem DC:
- **Users** (`OU=Users,DC=ad,DC=local`):
  `{ uid, dn, displayName, salt, passHash, iter, groups = { "Domain Users", ... }, disabled = false, smartcard = { pub, pinVerifier, enabled, fails } | nil }`
- **Computers** (`OU=Computers,DC=ad,DC=local`):
  `{ cn, dn, computerId, ip, groups = {}, gpoOverride = {} }`
- **Groups** (`OU=Groups,DC=ad,DC=local`):
  `{ cn, dn, members = { "uid1", ... } }`
- **GPOs** (`OU=GPOs,DC=ad,DC=local`):
  Liste von Policy-Objekten mit `id`, `name`, `target` (`"all"`, `"group:<name>"`, `"user:<uid>"`, `"computer:<id>"`), `priority`, und `settings`:
  ```lua
  settings = {
    netDrives = { { share = "public", label = "Public" }, { share = "profiles", label = "Home" } },
    pathExtra = { "/net/apps" },
    roamingProfile = true,
    lockdown = {
      disableTerminate = false,
      disableRun = false,
      disableLua = false,
      disableShell = false,
      allowedApps = nil, -- nil = alle erlaubt, sonst Liste {"Dateien", "Office", ...}
    }
  }
  ```

### 3.2 DC-Protokoll (TCP Port `389`)

#### A. Challenge-Response-Authentifizierung
1. **`auth_challenge`** (Client → DC, Passwort/Service):
   `{ id, op = "auth_challenge", uid = "alice", computerId = 5 }`
   Antwort (DC → Client):
   `{ id, ok = true, challenge = "<32hex>", salt = "<16hex>", iter = 200, smartcardAllowed = true }`
   *(DC speichert `challenge` mit 30 s TTL und Einmalverwendung. Unbekannte Benutzer bekommen eine gleich aussehende Antwort mit stabilem Pseudo-Salt.)*
2. **`sc_challenge`** (Client → DC, Smartcard):
   `{ id, op = "sc_challenge", computerId = 5 }`
   → `{ id, ok = true, challenge = "<32hex>", domain = "ad.local", pinIter = 400 }`
   *(60 s TTL, Einmalverwendung, nur für `mode = "smartcard"` gültig.)*
3. **`auth_verify`** (Client → DC):
   - Passwort-Modus:
     `proof = hmacSha256(kdf(password, salt, iter), challenge)`
   - Service-/Turtle-Modus (Headless-Auth via `/etc/ad_machine.key`):
     `proof = hmacSha256(serviceKeyHash, challenge)`
   - Smartcard-Modus (NFC-Karte, siehe Abschnitt 5):
     `signature` = Ed25519-Unterschrift der Karte über `"ad-login:v1:<domain>:<challenge>"`,
     `pinProof = hmacSha256(kdf(pin, "ad-pin:" .. pub, pinIter), "ad-pin-proof:" .. challenge)`.
     Der DC findet den Benutzer über `pub`, prüft die Unterschrift mit dem Cryptographic Accelerator und den `pinProof` gegen den gespeicherten `pinVerifier`.
   Anfrage (Passwort/Service):
   `{ id, op = "auth_verify", uid = "alice", computerId = 5, mode = "password"|"service", challenge = "...", proof = "..." }`
   Anfrage (Smartcard):
   `{ id, op = "auth_verify", computerId = 5, mode = "smartcard", challenge = "...", pub = "<64hex>", signature = "<128hex>", pinProof = "<64hex>" }`
   Antwort:
   `{ id, ok = true, token = "<64hex>", expiresAt = <epoch_ms>, renewSecret = "<64hex>", sitzungBis = <epoch_ms>, user = { uid, displayName, groups }, gpo = { ... } }`
   Fehlercodes: `ERR_AUTH` (falsch), `ERR_LOCKED` (Bremse/Sperre aktiv).
   `renewSecret` bekommt nur der anmeldende Rechner (für die Token-Erneuerung, siehe B). Es wird nie an Dienste weitergegeben; `token_introspect` liefert es nicht. Der DC gibt es **nur über TLS** aus (oder ohne TLS, wenn `erneuerungOhneTls = true` in `/etc/ad_dc.cfg` steht); ohne `renewSecret` lässt sich das Token nicht verlängern und endet nach `tokenTtl`.
   `sitzungBis` = Ende der Sitzung trotz Erneuerung (Anmeldung + `maxSitzungStunden`, fehlt bei unbegrenzter Dauer); `expiresAt` liegt nie danach.
4. **Schutz gegen Raten:**
   - Passwort: nach `maxPasswordFails` (Standard 5) Fehlversuchen wird das Konto 30 s gebremst, danach jeweils doppelt so lange (max. 15 min).
   - Smartcard: nach `maxSmartcardFails` (Standard 5) falschen PINs wird die Karte gesperrt, bis ein Admin sie entsperrt.

#### B. SSO-Token-Verwaltung (für SMB-Server, AI-Gateway, Clients)
- **`token_introspect`**:
  `{ id, op = "token_introspect", token = "...", serviceSecret = "<optional>" }`
  → `{ id, ok = true, valid = true, uid = "alice", groups = {...}, computerId = 5, expiresAt = <epoch_ms> }`
  *(Wenn auf dem DC ein `serviceSecret` konfiguriert ist, müssen Dienste wie `smb_server` und `ai_gateway` es mitsenden.)*
- **`token_revoke`** (Logout / Auto-Lock):
  `{ id, op = "token_revoke", token = "..." }`
  → `{ id, ok = true }`
- **Token-Erneuerung** (zweistufig, verlängert das Token an Ort und Stelle – gleiches Token, neue Ablaufzeit; SMB-Handles und -Locks bleiben gültig):
  1. **`token_renew_challenge`**: `{ id, op = "token_renew_challenge", token }` → `{ id, ok = true, challenge = "<32hex>" }`
     *(Nur für ein gültiges, nicht abgelaufenes Token eines aktiven Kontos. Die Challenge gilt 30 s, einmal, nur für dieses Token und nur für die Erneuerung.)*
  2. **`token_renew`**: `{ id, op = "token_renew", token, computerId, challenge, proof }`
     mit `proof = hmacSha256(renewSecret, "ad-renew:v1:" .. challenge)`
     → `{ id, ok = true, expiresAt = <epoch_ms>, sitzungBis = <epoch_ms>, user = {...}, gpo = {...} }` (Gruppen und GPO frisch vom DC)
  - Der DC prüft: Challenge (Zweck, Token, Alter, Einmalverwendung), Token noch gültig, Konto vorhanden und aktiv, Anfrage von derselben IP und `computerId` wie bei der Anmeldung, `proof` passt.
  - Smartcard-Sitzungen: Die Karte muss noch zum Konto gehören und freigegeben sein, sonst `ERR_LOCKED` (gesperrte oder widerrufene Karte verlängert nichts).
  - **Höchstdauer:** Verlängert wird höchstens bis Anmeldung + `maxSitzungStunden` (`/etc/ad_dc.cfg`, Standard 12, `0` = unbegrenzt). Ist das erreicht, antwortet der DC mit `ERR_AUTH` („Höchstdauer der Sitzung erreicht“); die Sitzung endet und der Desktop sperrt. Damit hält auch jemand, der Token und `renewSecret` erbeutet hat (Programm am selben Rechner, Mithörer ohne TLS), eine Sitzung nicht unbegrenzt offen. Mit `maxSitzungStunden = 0` entfällt diese Grenze: Dann enden Sitzungen nur durch Abmelden, Ablauf ohne Erneuerung, Deaktivieren, Löschen oder neues Passwort.
  - Fehler: `ERR_AUTH` (Token/Challenge/Nachweis/Rechner/Höchstdauer), `ERR_LOCKED` (Karte). Ein Dienst, der nur das Token sieht, kann es nicht verlängern; ein mitgeschnittener `token_renew` lässt sich nicht wiederholen.
  - **Ohne TLS** gibt der DC kein `renewSecret` aus (siehe A), außer mit `erneuerungOhneTls = true`. Dann ist es abhörbar: Ein Mithörer kann die Sitzung bis zur Höchstdauer verlängern (die IP-Bindung schützt im Modem-Netz kaum, Absender sind fälschbar).
  - Die Bremse gegen Passwort-Raten verhindert die Erneuerung nicht (sonst könnte ein Angreifer mit falschen Passwörtern fremde Sitzungen beenden).
  - Wird ein Konto deaktiviert (`ldap_upsert_user` mit `disabled = true`) oder gelöscht, verwirft der DC sofort alle Tokens des Kontos. Ein neues Passwort bzw. ein neuer Dienstschlüssel (`ldap_upsert_user` mit anderem `passHash`, z. B. `ad_admin add` oder `ad_admin service`) verwirft ebenfalls alle Tokens des Kontos – bis auf das Token, mit dem ein Admin gerade sein eigenes Passwort ändert.
  - Client (`ad_client`): `erneuerungFaellig()` ab 80 % der Laufzeit (nicht mehr, wenn `expiresAt` schon `sitzungBis` erreicht hat), `erneuern()`, `daemon()` (Hintergrunddienst; bei nicht erreichbarem DC neue Versuche bis zum Ablauf, bei Ablehnung keine weiteren Versuche – die Sitzung läuft dann normal ab).

#### C. Verzeichnis- & GPO-Operationen (Admin-Token erforderlich für Schreibzugriffe)
- **`ldap_search`**: `{ id, op = "ldap_search", token, baseDn, filter }` → `{ id, ok = true, entries = {...} }`
- **`ldap_upsert_user`**: `{ id, op = "ldap_upsert_user", token, user = {...} }` → `{ id, ok = true }`
- **`ldap_delete_user`**: `{ id, op = "ldap_delete_user", token, uid }` → `{ id, ok = true }`
- **`sc_enroll_begin`** / **`user_set_smartcard`**: Smartcard ausstellen, entsperren, widerrufen (siehe 5.2)
- **`gpo_get`**: `{ id, op = "gpo_get", token, computerId }` → `{ id, ok = true, gpo = {...} }`
- **`gpo_list`**: `{ id, op = "gpo_list", token }` → `{ id, ok = true, gpos = { {...}, ... } }`
- **`gpo_set`**: `{ id, op = "gpo_set", token, policy = {...} }` → `{ id, ok = true }`
  *(Legt die GPO an oder ersetzt die mit gleicher `id`. `id` aus Buchstaben, Ziffern, `_` und `-`; `target` Text, `priority` Zahl, `settings` Tabelle – sonst `ERR_BAD_REQUEST`.)*
- **`gpo_delete`**: `{ id, op = "gpo_delete", token, gpoId }` → `{ id, ok = true }` *(die `default_domain`-GPO lässt sich nicht löschen)*
- Kommandozeile: `ad_admin gpo` (anzeigen), `ad_admin gpo set <id> [ziel] [prio] [schluessel=wert ...]`, `ad_admin gpo del <id>`. GPOs gelten ab der nächsten Anmeldung bzw. Token-Erneuerung.

---

## 4. Modul 2: SMB-Fileserver & `/net`-VFS-Overlay (`smb_server`, `smb_client`)

### 4.1 Freigaben & ACLs (`/etc/smb_server.cfg`)
Der `smb_server` bindet lokal angeschlossene *Disk Drives* (z. B. `drive_0`, `left`) oder lokale Ordner ein; Clients haben keinen direkten Zugriff auf diese Drives im Wired-Netzwerk.
```lua
shares = {
  public   = { path = "/disk/public", read = { "Domain Users" }, write = { "Domain Users" } },
  profiles = { path = "/disk/profiles", ownerHome = true, read = { "Domain Admins" }, write = { "Domain Admins" } },
}
```
Bei `ownerHome = true` darf Benutzer `alice` automatisch `/profiles/alice/...` lesen und schreiben.

### 4.2 SMB-Protokoll (TCP Port `445`)
Jede Anfrage enthält `token` (AD-Session-Token). Der Server validiert das Token gegen den DC (mit kurzem Server-Cache von 15 s) und prüft die Share-ACL.

- **`smb_list_shares`**: `{ id, op = "smb_list_shares", token }` → `{ id, ok = true, shares = { "public", "profiles" } }`
- **`smb_stat`**: `{ id, op = "smb_stat", token, path = "/public/test.txt" }` → `{ id, ok = true, exists = true, isDir = false, size = 123, readOnly = false, locked = false }`
- **`smb_list`**: `{ id, op = "smb_list", token, path = "/public" }` → `{ id, ok = true, entries = { { name = "a.txt", isDir = false, size = 10, readOnly = false }, ... } }` *(füttert direkt den Client-Stat-Cache; temporäre Dateien `.~smb-*` offener Schreib-Handles fehlen, Pfade mit solchen Namen lehnt der Server bei allen Operationen mit `ERR_FORBIDDEN` ab)*
- **`smb_mkdir`**: `{ id, op = "smb_mkdir", token, path }` → `{ id, ok = true }`
- **`smb_delete`**: `{ id, op = "smb_delete", token, path }` → `{ id, ok = true }`
- **`smb_move`**: `{ id, op = "smb_move", token, src, dst }` → `{ id, ok = true }`
- **`smb_open`**: `{ id, op = "smb_open", token, path, mode = "r"|"w"|"a", ref = "<hex>" }`
  → `{ id, ok = true, handle = "h_1", lockToken = "lk_1", size = 123, expiresAt = <epoch_ms>, lockTtl = 60 }`
  - `ref` (optional): Kennung des Clients für dieses Öffnen. Kommt die Antwort nicht an (Zeitlimit, Strg+T), verwirft der Client das Handle über `smb_close { ref, verwerfen = true }`; ein danach noch eintreffendes `smb_open` mit derselben `ref` lehnt der Server ab.
  - Schreiben (`"w"`, `"a"`) geht in eine temporäre Datei `.~smb-<handle>-<name>` neben dem Ziel (bei `"a"` mit Kopie des alten Inhalts). Erst `smb_close` ersetzt die Zieldatei; bis dahin sehen andere die alte Datei. Ein Verzeichnis als Ziel wird abgelehnt (`ERR_BAD_REQUEST`).
- **`smb_read_chunk`**: `{ id, op = "smb_read_chunk", token, handle, offset, length = 2048 }`
  → `{ id, ok = true, data_b64 = "<base64>", eof = false }`
- **`smb_write_chunk`**: `{ id, op = "smb_write_chunk", token, handle, data_b64 = "<base64>" }`
  → `{ id, ok = true, written = <n> }`
- **`smb_close`**: `{ id, op = "smb_close", token, handle | ref, verwerfen = false }` → `{ id, ok = true, verworfen = false }`
  - Ohne `verwerfen` speichert `smb_close` (Schreib-Handle: temporäre Datei ersetzt das Ziel). Mit `verwerfen = true` wird nichts gespeichert, die alte Datei bleibt.
  - Unbekanntes oder abgelaufenes Handle: `ERR_NOT_FOUND` (beim Schreiben ist dann nichts gespeichert); mit `verwerfen = true` dagegen `ok = true, verworfen = false`.
- **`smb_lock_renew`**: `{ id, op = "smb_lock_renew", token, lockTokens = { "lk_1", ... } }` → `{ id, ok = true, renewed = <n>, expiresAt = <epoch_ms>, fehlend = { ... } }`
  - Verlängert nur die genannten Locks dieses Tokens; eine leere Liste ist ein reines Lebenszeichen. `fehlend` = genannte Locks, die der Server nicht (mehr) kennt – deren Handles sind geschlossen. *(Ohne `lockTokens` – alte Clients – verlängert er alle Locks des Tokens.)*
- **`smb_release_locks`**: `{ id, op = "smb_release_locks", token }` → `{ id, ok = true, released = <n> }` *(schließt alle Handles des Tokens ohne zu speichern)*

### 4.3 Atomares File-Locking
- Schreibmodi (`"w"`, `"a"`) erwerben automatisch ein **exklusives Lock**, Lesemodi (`"r"`) ein **Shared-Lock** – je Handle genau eins, gültig `lockTtl` Sekunden (`/etc/smb_server.cfg`, Standard 60). Jeder Zugriff über das Handle (`smb_read_chunk`, `smb_write_chunk`) verlängert es.
- Läuft ein Lock ab, schließt der Server auch das Handle: Nicht abgeschlossenes Schreiben wird verworfen (temporäre Datei gelöscht), spätere Zugriffe auf das Handle scheitern. Reste nach einem Absturz des Servers löscht er beim Start.
- **Client (`smb_client`):** Der Daemon verlängert nur die Locks der Handles, die bei ihm noch offen sind (alle 25 s, bei kurzer `lockTtl` alle `lockTtl/3` s). Nicht mehr offen ist ein Handle, sobald es geschlossen wurde, kein Programm es mehr referenziert (Strg+T, vergessenes `close`; erkannt per Garbage Collection), es länger als `handleLeerlauf` Sekunden (`/etc/smb.cfg`, Standard 600, `0` = nie) unbenutzt war oder ein Zugriff gescheitert ist. Solche Handles lässt der Client vor dem nächsten Öffnen/Löschen/Verschieben bzw. bei der nächsten Wartung verwerfen (`smb_close` mit `verwerfen = true`); klappt das nicht, verfällt der Lock nach `lockTtl`.
- Ein Programm erfährt das beim nächsten Zugriff auf das Handle (Fehler). Lese-, Schreib- und Speicherfehler (`close`) meldet das Handle als Lua-Fehler statt sie zu verschlucken – ein abgebrochenes Lesen sieht nie wie ein vollständiges Dateiende aus.
- Beim Auto-Lock (siehe 5.4) oder Logout ruft der Client sofort `smb_release_locks` auf (mit Zeitlimit; scheitert es, verfallen die Locks nach ihrer `lockTtl`).

### 4.4 `/net`-VFS-Overlay (`smb_client.lua`)
- Wrappt die globale `fs`-API (`fs.list`, `fs.exists`, `fs.isDir`, `fs.isReadOnly`, `fs.getSize`, `fs.open`, `fs.makeDir`, `fs.delete`, `fs.move`, `fs.copy`, `fs.getDir`, `fs.attributes`, `fs.getFreeSpace`) und hält eine persistente TCP-Verbindung mit automatischem Reconnect.
- Alle Pfade außerhalb von `/net` werden unverändert an die Original-`fs`-Funktionen durchgereicht.
- Pfade unter `/net` werden über `smb_server` abgewickelt (mit 2 s Metadaten-/Listen-Cache, der bei Mutationen invalidiert wird).
- `fs.open("/net/...", "r"|"w"|"a")` liefert ein standardkonformes CraftOS-File-Handle (`read`, `readLine`, `readAll`, `write`, `writeLine`, `flush`, `close`), das intern Chunking nutzt.
- **Zeitlimit:** `smb_client.mitZeitlimit(sekunden, fn, ...)` führt `fn` mit einem Zeitbudget für alle SMB-Zugriffe der aufrufenden Coroutine aus (Rückgabe wie `pcall`). Verbindungsaufbau, Antwort-Wartezeit und das Warten auf eine belegte Verbindung werden auf die Restzeit gekürzt; danach schlagen Zugriffe sofort fehl (kein Reconnect-Versuch mehr). Ohne Limit gelten 6 s (Verbinden) und 15 s (Antwort). Eine Verbindung ohne Antwort wird verworfen, ohne auf die Gegenseite zu warten.

---

## 5. Modul 3: Smartcard (NFC) & Desktop-Integration

### 5.1 Hardware: Classic Peripherals
Die Smartcards sind **NFC-Karten** der Mod *Classic Peripherals* (in FTB Evolution enthalten).

| Ort | Gerät | Zweck |
|---|---|---|
| Client / Desktop | NFC Reader | Karte unterschreibt Login-Challenges |
| Ausstellungs-PC | NFC Reader + Cryptographic Accelerator | Schlüssel erzeugen, Karte beschreiben |
| Domain Controller | Cryptographic Accelerator | Ed25519-Unterschriften prüfen, sicherer Zufall |

Jede Karte hat einen Ed25519-Schlüssel, der in den Speicherdaten des Minecraft-Servers liegt. Lua bekommt nur Unterschrift (`nfc_sign`) und öffentlichen Schlüssel zu sehen.

Sichtbarer Karteninhalt (nicht geheim): `"ad1:<domain>:<uid>"`.

### 5.2 Ausstellen (`smartcard_admin issue <uid>`)
1. Admin meldet sich an, `sc_enroll_begin { token, uid }` → `{ nonce, domain, pinIter }` (120 s gültig, nur für diesen Admin und Benutzer).
2. Der Ausstellungs-PC erzeugt mit dem Accelerator einen **frischen** Schlüssel und schreibt ihn mit `readonly = true` auf die Karte (`nfc_write` muss `success` melden).
3. Die Karte unterschreibt `"ad-enroll:v1:<domain>:<uid>:<nonce>"`; der öffentliche Schlüssel muss zum erzeugten passen.
4. `user_set_smartcard { token, uid, nonce, pub, signature, pinVerifier }` – der DC prüft Nonce und Unterschrift und speichert `pub` + `pinVerifier`. Eine Karte gehört höchstens einem Konto.

Weitere Admin-Operationen: `user_set_smartcard { uid, unlockOnly = true }` (entsperren), `{ uid, remove = true }` (widerrufen).

### 5.3 Schutzmodell
- **Kopieren:** Kartendaten zu kopieren nützt nichts, der Schlüssel ist nicht auslesbar. Einen fremden Schlüssel auf die Karte zu schreiben verhindert `readonly`.
- **Manipulierter Client:** Ohne Unterschrift der echten Karte über die aktuelle Challenge gibt es kein Token.
- **PIN:** Wird am DC geprüft (nicht auf der Karte) – die Fehlversuch-Sperre greift also wirklich. Der DC speichert nur einen PIN-Verifier.
- **Replay:** Challenges sind einmalig, kurzlebig und an ihren Zweck gebunden.

**Bekannte Grenzen** (auch bei echten Smartcards ähnlich):
- Ein manipulierter Terminal-PC kann ein einzelnes Durchziehen für eine Anmeldung missbrauchen.
- Hält jemand während der Ausstellung einen Pocket Computer an den Leser, sieht er den neuen Schlüssel. Die Ausstellung bricht dann ab (kein `nfc_write`), und nichts wird registriert – die Karte ist aber schreibgeschützt und muss weggeworfen werden. Ausstellen also an einem geschützten Ort.
- Spieler im Kreativmodus bzw. Operatoren können Items samt UUID klonen.

### 5.4 Desktop-Integration (`desktop.lua`)
- Wenn `ad_client` installiert/konfiguriert ist (`/etc/ad.cfg` existiert):
  - **Login-Screen:** Blockiert den Desktop vor dem Start der User-Apps und lässt sich nicht mit Strg+T beenden. Benutzer + Passwort oder – wenn ein NFC Reader angeschlossen ist – Karte durchziehen und PIN eingeben.
  - **Token-Erneuerung:** Der Desktop startet `ad_client.daemon` als Hintergrunddienst. Er verlängert das Token bei 80 % seiner Laufzeit (`token_renew`, siehe 3.2 B). Klappt das nicht (DC nicht erreichbar, Konto deaktiviert, Passwort geändert, Karte gesperrt, Höchstdauer erreicht, DC ohne TLS), sperrt der Desktop wie bisher, sobald das Token abläuft. Gruppen und GPO aus der Erneuerung gelten sofort (Symbole und Startmenü werden neu gezeichnet).
  - **Auto-Lock:** „Sperren / Abmelden“ im Startmenü, die eigene Karte erneut durchziehen, den Leser abbauen oder ein abgelaufenes Token sperren sofort:
    1. Bildschirm abdecken („Desktop wird gesperrt …“),
    2. offene Profiländerungen hochladen und `smb_client.releaseAllLocks()` – zusammen höchstens 5 s (`smb_client.mitZeitlimit`), auch wenn der Fileserver nicht antwortet oder ein Fenster gerade auf `/net` wartet,
    3. lokal abmelden (`ad_client.abmeldenLokal()`),
    4. `token_revoke` in einem Hintergrunddienst (`ad_client.widerrufen`), damit ein nicht erreichbarer DC den Lock-Screen nicht aufhält,
    5. Lock-Screen.
  - **Desktop beenden, Neu starten, Herunterfahren:** wie Auto-Lock, aber `token_revoke` sofort (höchstens 3 s).
  - **GPO-Anwendung:** Wendet `pathExtra`, `netDrives`, `lockdown` (inkl. Blockierung von `terminate` in Apps für Nicht-Admins und Filterung erlaubter Apps) und Roaming Profiles an.
  - **Roaming-Profil** (GPO `roamingProfile = true`): Hintergrund und Uhr gehören dann dem Benutzer. Nur diese beiden Werte stehen im Profil und werden geprüft (`hintergrund` = eine der 16 Farben, `uhr` = `"echt"` oder `"spiel"`); die Programmliste bleibt Sache des Rechners und wird weder hochgeladen noch aus einem Profil übernommen.
    - Server: `/net/profiles/<uid>/desktop.cfg` als `{ stand = <epoch_ms>, cfg = { hintergrund, uhr } }` (Freigabe `profiles`, nur der Benutzer selbst und Domain Admins). Lokale Kopie: `/.profile/<uid>.cfg` als `{ stand, cfg, offen = bool }`. `stand` ist der Zeitpunkt der letzten Änderung (`os.epoch("utc")`); ein Stand mehr als 60 s in der Zukunft zählt als 0.
    - **Speichern** (Einstellungen geändert): neuer `stand`, erst lokal mit `offen = true`, dann Upload (höchstens 5 s). Gespeichert ist er erst, wenn `close` am Server klappt (siehe 4.3) – sonst bleibt dort das alte Profil. Danach `offen = false`, aber nur, wenn inzwischen keine neuere Änderung kam.
    - **Abgleich beim Anmelden, Sperren und Abmelden:** Der neuere `stand` gewinnt. Eine `offen`e lokale Kopie wird nur hochgeladen, wenn der Server keinen neueren Stand hat; sonst gilt der Server und ersetzt die lokale Kopie.
    - **Anmelden:** Einstellungen des Rechners, darüber das Profil aus dem Abgleich; ist der Server nicht erreichbar (höchstens 5 s), die lokale Kopie. Ein anderer Benutzer bekommt die Einstellungen des Rechners, nicht die seines Vorgängers.
    - **Kaputte Profile** (nicht lesbar oder ein Wert ungültig) gelten nicht und überschreiben keine gute Kopie. Scheitert das Laden ganz, gelten die Einstellungen des Rechners, die Taskleiste zeigt „Profilfehler“, der Desktop läuft weiter. Alte Profile ohne `stand` werden gelesen (Server-Kopie mit Stand 0).
    - Ohne Roaming-Profil speichert der Desktop wie bisher nur in `/.desktop.cfg`.
  - **Fehler im Desktop** (auch beim Start nach der ersten Anmeldung): Der Desktop meldet ab (wie „Desktop beenden“), bevor er mit „Desktop-Fehler“ endet – die Sitzung bleibt nie in der Shell zurück.
  - **UAC / Sudo-Dialog:** `_G.__ad_sudo(grund)` fragt Passwort oder Smartcard ab. Gültig sind der angemeldete Benutzer oder ein Domain Admin; die bestehende Sitzung bleibt unverändert.

---

## 6. Modul 4: Zentrales AI-Gateway (`ai_gateway`, `ai_client`, `ai_chat`)

### 6.1 Gateway-Protokoll (TCP Port `8080`)
- **`ai_respond`**:
  ```json
  {
    "id": 1,
    "op": "ai_respond",
    "token": "<ad_sso_token>",
    "input": "Analysiere dieses Log...",
    "instructions": "Optionaler System-Prompt",
    "model": "optional_override",
    "tools": [ { "type": "function", "name": "turtle_dig", "description": "...", "parameters": {} } ],
    "previous_response_id": "resp_..."
  }
  ```
  Antwort:
  ```json
  {
    "id": 1,
    "ok": true,
    "response_id": "resp_...",
    "output_text": "...",
    "tool_calls": [ { "call_id": "call_1", "name": "turtle_dig", "arguments": {} } ]
  }
  ```
- **Gateway-Interna:**
  - Validiert `token` beim DC (`token_introspect`).
  - Prüft Sliding-Window-Rate-Limit pro `uid` (z. B. `20` Anfragen / `60` s).
  - Sendet `http.post` an die konfigurierte OpenAI Responses API (`baseUrl`, Standard `https://api.openai.com/v1/responses`) mit `Authorization: Bearer <apiKey>` (API-Key verlässt niemals den Server).

---

## 7. Paket-Struktur in `pakete.lua`

Saubere Trennung zwischen gemeinsamen Bibliotheken (`intern = true`), Client-Paketen und Server-Paketen:

| Paketname | Typ | Dateien | Abhängigkeiten (`braucht`) |
|---|---|---|---|
| `ent-krypto` | intern | `ent_krypto.lua`, `ent_proto.lua` | – |
| `ad-basis` | intern | `ad_client.lua` | `netz-basis`, `ent-krypto` |
| `ad-dc` | Server | `ad_dc.lua`, `ad_admin.lua` | `netz-basis`, `ent-krypto` |
| `smb-basis` | intern | `smb_client.lua` | `netz-basis`, `ent-krypto`, `ad-basis` |
| `smb-server` | Server | `smb_server.lua` | `netz-basis`, `ent-krypto` |
| `smartcard` | Client | `smartcard.lua` | `ent-krypto`, `ad-basis` |
| `smartcard-admin` | Admin | `smartcard_admin.lua` | `smartcard`, `ad-basis` |
| `ai-client` | Client | `ai_client.lua`, `ai_chat.lua` | `netz-basis`, `ent-krypto`, `ad-basis` |
| `ai-gateway` | Server | `ai_gateway.lua` | `netz-basis`, `ent-krypto` |
