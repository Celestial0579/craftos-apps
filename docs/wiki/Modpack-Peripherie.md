# Modpack-Peripherie (FTB Evolution)

Welche Blöcke aus den Mods des Servers ein Computer ansprechen kann – und
welche App dafür vorgesehen ist. Ziel: Jedes Modul lässt sich mit einer
Oberfläche bedienen, auch ohne Programmierkenntnisse.

## So entstand die Liste

- Grundlage ist die Mod-Liste des Servers: 495 Mods, davon **19 mit
  CC: Tweaked-Anbindung**. Die JAR-Dateien wurden nur gelesen, nicht
  ausgeführt. Funktionsnamen stammen aus den Markierungen `@LuaFunction`
  (CC: Tweaked) und `@ComputerMethod` (Mekanism).
- Grenzen: Funktionen, die erst zur Laufzeit entstehen, fehlen (PneumaticCraft,
  Immersive Engineering, EnderIO, bei Mekanism die Werte-Abfragen wie
  `getTemperature`). Im Spiel zeigt `peripheral.getMethods("<name>")` die
  vollständige Liste.
- Typnamen (für `peripheral.find`) stehen dabei, wo sie sicher sind.

## CC: Tweaked selbst – gilt für Blöcke aller Mods

| Typ | Funktionen | Wofür |
|---|---|---|
| `inventory` | `list`, `getItemDetail`, `pushItems`, `pullItems`, `size` | jede Kiste, Maschine, Schublade |
| `fluid_storage` | `tanks`, `pushFluid`, `pullFluid` | jeder Tank |
| `energy_storage` | `getEnergy`, `getEnergyCapacity` | jeder Energiespeicher (FE): Mekanism-Würfel und Induktionsmatrix, Create-Additions-Akku, EnderIO, … |

Damit braucht ein Energie- oder Kisten-Programm keine Sonderwege je Mod.

## Mods mit eigenen Funktionen

| Mod | Blöcke (Typ) | Wichtige Funktionen | App |
|---|---|---|---|
| **Advanced Peripherals** 0.8 | ME Bridge (`me_bridge`), RS Bridge (`rs_bridge`) | `getItems`, `getItem`, `exportItem`, `importItem`, `craftItem`, `isCrafting`, `getUsedItemStorage`, `getMaxItemStorage`, `getEnergyUsage`, `getCraftingCPUs` (ME), `getCrafters` (RS) | **lager** |
| | Energy Detector (`energy_detector`) | `getTransferRate`, `getTransferRateLimit`, `setTransferRateLimit` | **energie** |
| | Inventory Manager (`inventory_manager`) | `list`, `exportItem`, `importItem`, `getOwner`, `getEmptySlots` | lager (Ausbau) |
| | Player Detector (`player_detector`) | `getOnlinePlayers`, `getPlayersInRange`, `isPlayerInRange`, `getPlayer` | Tür / Alarm |
| | Chat Box (`chat_box`) | `sendMessage`, `sendToast`, `sendFormattedMessage` | Benachrichtigungen |
| | Environment Detector (`environment_detector`) | `getBiome`, `getTime`, `isRaining`, `getMoon`, `scanEntities` | Wetter / Zeit |
| | Geo Scanner (`geo_scanner`) | `scanBlocks`, `chunkAnalyze` | Erzsucher |
| | Block Reader, NBT Storage, Colony Integrator (nur mit MineColonies), Smart Glasses, Automata-Turtles | siehe `peripheral.getMethods` | später |
| **Mekanism** 10.7 (+ Generators) | Spaltreaktor (Logik-Adapter / Port) | `activate`, `scram`, `getStatus`, `getDamagePercent`, `getCoolantFilledPercentage`, `setBurnRate`, `getMaxBurnRate` | **reaktor** |
| | Induktionsmatrix (Port) | `getLastInput`, `getLastOutput`, `getTransferCap`, `getInstalledCells` (Energie generisch) | energie |
| | Maschinen und Fabriken, Kessel, Turbine, Fusion, SPS | Stand, Fortschritt, Konfiguration | Maschinen-Übersicht |
| | QIO (Laufwerke, Im-/Exporter, Redstone-Adapter) | `getFrequencyItemCount`, `getFrequencyItemCapacity`, Filter | lager (Ausbau) |
| | Digital Miner, Teleporter, Logistical Sorter | Start/Stopp, Filter, Frequenzen | später |
| **Draconic Evolution** | Energiekern-Pylon (`draconic_rf_storage`) | `getEnergyStored`, `getMaxEnergyStored`, `getInputPerTick`, `getOutputPerTick` | energie (Ausbau) |
| | Flow Gate (`flow_gate`) | `getFlow`, `setSignalHighFlow`, `setSignalLowFlow`, `setOverrideEnabled`, `setFlowOverride` | energie (Ausbau) |
| | Reaktor (`draconic_reactor`) | `getReactorInfo`, `chargeReactor`, `activateReactor`, `stopReactor`, `toggleFailSafe` | Reaktor-Wächter (heikel) |
| **Create** 6.0 | Stock Ticker | `list`, `stock`, `requestFiltered` | Bestell-Terminal |
| | Display Link, Nixie Tube | `write`, `setCursorPos`, `clear` / `setText` | Anzeigen |
| | Station, Signal, Track Observer | Fahrpläne, Zugnamen, `isTrainPresent`, `setForcedRed` | Bahnhof |
| | Packager, Repackager, Postbox, Frogport, Redstone Requester, Table Cloth Shop | Pakete, Adressen, Bestellungen | Logistik |
| | Speed Controller, Stress/Speed Gauge, Sequenced Gearshift, Sticker | `setTargetSpeed`, `getStress`, `rotate`, `move` | Kinetik-Pult |
| **Create Crafts & Additions** | Elektromotor, Servo-Motor, Akku, Digital Adapter, Redstone-Relais | `setSpeed`, `rotate`, `getEnergy`, `getPercent`, `getThroughput` | Kinetik-Pult / energie |
| **Create Aeronautics, Create Propulsion, Gadgets and Gizmos** | Sensoren (Höhe, Neigung, Geschwindigkeit), Triebwerke, Lager, Steuerpulte | `getHeight`, `getAngles`, `getVelocity`, `setThrottle`, `setAngles` | Flugpult (später) |
| **Energy Meter** | Energiezähler (`energymeter`) | `getEnergyRate`, `getTotalEnergy`, `getTransferLimit`, Ereignis `energymeter_changed` | **energie** |
| **Classic Peripherals** | NFC-Leser, Krypto-Beschleuniger | schon im Desktop-Login (Smartcards) | vorhanden |
| | Funkturm (`radio_tower`), RFID-Scanner, Scanner | `broadcast`, `setFrequency`, `scan` | später |
| **Supplementaries** | Kanone (`cannon`), Lautsprecher | `setPitch`, `setYaw`, `setPower`, `ignite` | später |
| **Neo Vitae** | Altar (`ara_vitae`), Ritualstein, Spiritus-Speicher, Athanor | `getEssence`, `getCapacity`, `getProgress`, `getTier`, `isActive` | Altar-Monitor |
| **EnderStorage** | Ender-Kiste, Ender-Tank | keine eigene Anbindung; generisch als `inventory` / `fluid_storage` – gleiche Farbcodes haben an jedem Ort denselben Inhalt | geteiltes Lager zwischen Standorten |
| **DimStorage** | Dimensional Chest | über Advanced Peripherals: `getChannel`, `setChannel`, `getOwner`; Inhalt generisch als `inventory` | geteiltes Lager zwischen Standorten |
| **MoreRed CCT Compat** | Bündelkabel | über `redstone.getBundledInput` / `setBundledOutput` | Redstone-Pult |
| **Immersive Engineering, PneumaticCraft, EnderIO, Sable** | Anbindung vorhanden, Funktionen erst zur Laufzeit | im Spiel prüfen; Energie und Inventare gehen generisch | später |

## Reihenfolge

1. **energie** – Energie-Monitor: alle Energiespeicher, Energy Detector und
   Energy Meter auf einen Blick, Durchsatzgrenze einstellbar. Sofort nützlich,
   fast nur lesend. *Umgesetzt.*
2. **lager** – Lager-Terminal für ME- und RS-Bridge: suchen, auslagern,
   herstellen lassen. *Umgesetzt.*
3. **reaktor** – Mekanism-Spaltreaktor mit Notabschaltung bei Schaden, wenig
   Kühlmittel oder vollem Abfalltank.
4. Lager-Ausbau: Inventory Manager (direkt ins Spielerinventar), QIO,
   geteiltes Lager zwischen Standorten über EnderStorage oder DimStorage.
5. Player Detector + Chat Box: Tür, Begrüßung, Alarm.
6. Create: Bestell-Terminal (Stock Ticker), Bahnhofsanzeige (Station + Display Link).
7. Draconic Evolution: Energiekern und Flow Gate im Energie-Monitor, danach
   Reaktor-Wächter (nur mit gründlichen Tests).
8. Mekanism-Maschinenübersicht, Digital Miner, Neo-Vitae-Altar, Luftschiff-Pult.

Jede App bekommt Tests gegen nachgebildete Peripherie (`tests/lib/mock_module.lua`).
Funktionsnamen und Rückgabewerte bitte beim ersten Einsatz im Spiel gegen
`peripheral.getMethods` prüfen – die Nachbildung folgt der Mod-Dokumentation,
nicht dem echten Block.
