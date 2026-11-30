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
- **`MX`**: Mail-Routing für Domains (`{ pref = 10, host = "mail.ad.local" }`). `mailserver.lua` trägt zusätzlich zu seinem `A`-Record einen `MX`-Record ein; `mail.lua` und `mailserver.lua` fragen bevorzugt `MX` ab (mit Fallback auf `A`).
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
- `randomHex(bytes)` → Entropie aus `os.epoch("utc")`, `os.clock()`, `math.random()`, `os.getComputerID()` durch `sha256` gemischt
- `constEq(a, b)` → Konstantzeit-Vergleich für Hashes/MACs/Tokens
- `xorCrypt(data, keyHex)` → Stream-Verschlüsselung (Keystream aus `sha256(keyHex .. ":" .. blockIdx)`) für das lokale Smartcard-Secret

---

## 3. Modul 1: Domain Controller & AD-Client (`ad_dc`, `ad_client`, `ad_admin`)

### 3.1 Verzeichnisstruktur (`/var/ad/db.dat`)
Persistiert auf dem DC:
- **Users** (`OU=Users,DC=ad,DC=local`):
  `{ uid, dn, displayName, salt, passHash, iter, groups = { "Domain Users", ... }, disabled = false, smartcard = { diskId, cardPubHash, enabled } | nil }`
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
1. **`auth_challenge`** (Client → DC):
   `{ id, op = "auth_challenge", uid = "alice", computerId = 5 }`
   Antwort (DC → Client):
   `{ id, ok = true, challenge = "<32hex>", salt = "<16hex>", iter = 200, smartcardAllowed = true }`
   *(DC speichert `challenge` mit 30 s TTL und Einmalverwendung.)*
2. **`auth_verify`** (Client → DC):
   - Passwort-Modus:
     `proof = hmacSha256(kdf(password, salt, iter), challenge)`
   - Service-/Turtle-Modus (Headless-Auth via `/etc/ad_machine.key`):
     `proof = hmacSha256(serviceKeyHash, challenge)`
   - Smartcard-Modus:
     `proof = hmacSha256(sha256(cardSecret .. ":" .. diskId), challenge)`
     (Der DC speichert `cardPubHash = sha256(cardSecret .. ":" .. diskId)` und prüft `hmacSha256(cardPubHash, challenge)`. Nach 5 Fehlversuchen wird die Smartcard temporär/administrativ gesperrt.)
   Anfrage:
   `{ id, op = "auth_verify", uid = "alice", computerId = 5, mode = "password"|"smartcard"|"service", diskId = 42, challenge = "...", proof = "..." }`
   Antwort:
   `{ id, ok = true, token = "<64hex>", expiresAt = <epoch_ms>, user = { uid, displayName, groups }, gpo = { ... } }`

#### B. SSO-Token-Verwaltung (für SMB-Server, AI-Gateway, Clients)
- **`token_introspect`**:
  `{ id, op = "token_introspect", token = "...", serviceSecret = "<optional>" }`
  → `{ id, ok = true, valid = true, uid = "alice", groups = {...}, computerId = 5, expiresAt = <epoch_ms> }`
  *(Wenn auf dem DC ein `serviceSecret` konfiguriert ist, müssen Dienste wie `smb_server` und `ai_gateway` es mitsenden.)*
- **`token_revoke`** (Logout / Smartcard-Eject):
  `{ id, op = "token_revoke", token = "..." }`
  → `{ id, ok = true }`

#### C. Verzeichnis- & GPO-Operationen (Admin-Token erforderlich für Schreibzugriffe)
- **`ldap_search`**: `{ id, op = "ldap_search", token, baseDn, filter }` → `{ id, ok = true, entries = {...} }`
- **`ldap_upsert_user`**: `{ id, op = "ldap_upsert_user", token, user = {...} }` → `{ id, ok = true }`
- **`ldap_delete_user`**: `{ id, op = "ldap_delete_user", token, uid }` → `{ id, ok = true }`
- **`user_set_smartcard`**: `{ id, op = "user_set_smartcard", token, uid, diskId, cardPubHash, enabled }` → `{ id, ok = true }`
- **`gpo_get`**: `{ id, op = "gpo_get", token, computerId }` → `{ id, ok = true, gpo = {...} }`
- **`gpo_set`**: `{ id, op = "gpo_set", token, policy = {...} }` → `{ id, ok = true }`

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
- **`smb_list`**: `{ id, op = "smb_list", token, path = "/public" }` → `{ id, ok = true, entries = { { name = "a.txt", isDir = false, size = 10, readOnly = false }, ... } }` *(füttert direkt den Client-Stat-Cache)*
- **`smb_mkdir`**: `{ id, op = "smb_mkdir", token, path }` → `{ id, ok = true }`
- **`smb_delete`**: `{ id, op = "smb_delete", token, path }` → `{ id, ok = true }`
- **`smb_move`**: `{ id, op = "smb_move", token, src, dst }` → `{ id, ok = true }`
- **`smb_open`**: `{ id, op = "smb_open", token, path, mode = "r"|"w"|"a", lockMode = "shared"|"exclusive" }`
  → `{ id, ok = true, handle = "h_1", lockToken = "lk_1", size = 123, expiresAt = <epoch_ms> }`
- **`smb_read_chunk`**: `{ id, op = "smb_read_chunk", token, handle, offset, length = 2048 }`
  → `{ id, ok = true, data_b64 = "<base64>", eof = false }`
- **`smb_write_chunk`**: `{ id, op = "smb_write_chunk", token, handle, data_b64 = "<base64>" }`
  → `{ id, ok = true, written = <n> }`
- **`smb_close`**: `{ id, op = "smb_close", token, handle }` → `{ id, ok = true }`
- **`smb_lock_renew`**: `{ id, op = "smb_lock_renew", token, lockToken }` → `{ id, ok = true, expiresAt = <epoch_ms> }`
- **`smb_release_locks`**: `{ id, op = "smb_release_locks", token }` → `{ id, ok = true, released = <n> }`

### 4.3 Atomares File-Locking
- Schreibmodi (`"w"`, `"a"`) erwerben automatisch ein **exklusives Lock** (`ttl = 60` s); Lesemodi (`"r"`) ein **Shared-Lock**.
- Verwaiste Locks (z. B. nach Client-Absturz) verfallen nach `60` s automatisch, sofern der Client-Daemon sie nicht per `smb_lock_renew` (alle `25` s) verlängert.
- Bei `disk_eject` (Smartcard entfernt) oder Logout ruft der Client sofort `smb_release_locks` auf.

### 4.4 `/net`-VFS-Overlay (`smb_client.lua`)
- Wrappt die globale `fs`-API (`fs.list`, `fs.exists`, `fs.isDir`, `fs.isReadOnly`, `fs.getSize`, `fs.open`, `fs.makeDir`, `fs.delete`, `fs.move`, `fs.copy`, `fs.getDir`, `fs.attributes`, `fs.getFreeSpace`) und hält eine persistente TCP-Verbindung mit automatischem Reconnect.
- Alle Pfade außerhalb von `/net` werden unverändert an die Original-`fs`-Funktionen durchgereicht.
- Pfade unter `/net` werden über `smb_server` abgewickelt (mit 2 s Metadaten-/Listen-Cache, der bei Mutationen invalidiert wird).
- `fs.open("/net/...", "r"|"w"|"a")` liefert ein standardkonformes CraftOS-File-Handle (`read`, `readLine`, `readAll`, `write`, `writeLine`, `flush`, `close`), das intern Chunking nutzt.

---

## 5. Modul 3: Hardware-Smartcard-2FA & Desktop-Integration

### 5.1 Smartcard-Dateiformat (`<disk_mount>/.smartcard`)
```lua
{
  version = 1,
  uid = "alice",
  domain = "ad.local",
  diskId = 42,              -- muss mit disk.getID(side) uebereinstimmen
  salt = "<16hex>",
  iter = 200,
  encSecret = "<hex>",      -- xorCrypt(cardSecret, kdf(pin, salt .. ":" .. diskId, iter))
  mac = "<64hex>",          -- hmacSha256(kdf(...), uid .. ":" .. diskId .. ":" .. cardSecret)
}
```
- **Schutzmodell:**
  1. Kopieren der Datei auf eine andere Floppy scheitert an `disk.getID(side) ~= diskId`.
  2. Auslesen ohne PIN scheitert an `encSecret` + `mac`.
  3. Replay im Netzwerk scheitert an der DC-Challenge-Response (`hmacSha256(sha256(cardSecret .. ":" .. diskId), challenge)`).

### 5.2 Desktop-Integration (`desktop.lua`)
- Wenn `ad_client` installiert/konfiguriert ist (`/etc/ad.cfg` existiert):
  - **Login-Screen:** Blockiert den Desktop vor dem Start der User-Apps. Erkennt gesteckte Smartcards (`disk`-Event oder bereits eingelegte Diskette) und bietet direkt PIN-Eingabe für `card.uid` an; alternativ Username + Passwort.
  - **Auto-Lock (`disk_eject`):** Wird die zum Login genutzte Smartcard ausgeworfen, werden sofort:
    1. `smb_client.releaseAllLocks()` aufgerufen,
    2. `ad_client.logout()` (`token_revoke`) ausgeführt,
    3. alle laufenden Fenster pausiert und der Lock-Screen angezeigt.
  - **GPO-Anwendung:** Wendet `pathExtra`, `netDrives`, `lockdown` (inkl. Blockierung von `terminate` / `os.pullEventRaw` in Apps für Nicht-Admins und Filterung erlaubter Apps) und Roaming Profiles (`/net/profiles/<uid>/desktop.cfg`) an.
  - **UAC / Sudo-Dialog:** `ad_client.sudo(grund)` öffnet eine Abfrage für Passwort oder Smartcard-PIN vor administrativen Aktionen.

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
