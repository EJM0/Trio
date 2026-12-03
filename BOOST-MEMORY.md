# Boost in Trio – Gedächtnis

Was wir wissen, entschieden haben und wo es liegt. Neue Erkenntnisse unten im Protokoll anhängen. Plan: `BOOST-PLAN.md`.

## Arbeitsweise

- Elias baut und testet in Xcode; Claude baut nicht, außer auf Wunsch.
- Commits, Branches, Pushes nur auf Ansage. Kein `git commit -a` (Submodule, xcstrings).
- `Localizable.xcstrings` hält Elias uncommittet; Xcode trägt neue Strings selbst ein.
- Remote: EJM0-Forks per SSH. Force-Push nur per Skript, das Elias ausführt.

## Quelle: Boost

- Repo `Diabettech/Boost`, AGPL-3.0 wie Trio, Stand c1952b05f (2026-11-24). Nicht im offiziellen nightscout/AndroidAPS.
- Modelle: `app/src/main/assets/boost/`
  - `hypo_risk_model.json`: v12, 100 Bäume, 53 Features, P(< 70 mg/dL für ≥ 15 min binnen 90 min) laut `hypo_risk_meta.json` (Kotlin-Kommentar sagt fälschlich 4 h); trainiert auf 32 Nutzern, 3 Mio. Zyklen, AUC 0,83 (leave-one-user-out); wichtigste Features: cgm, sug_TDD, iob_bolusiob, hour, iob_basaliob
  - `hypo_risk_model_v13_shadow.json`: Refit, dieselben 53 Features, kalibriert auf 7,24 % Basisrate, nur Ranking vergleichbar
  - `meal_likelihood_model.json`: 50 Bäume, 8 Features (alte Basis-Features)
  - `hypo_four_column_*.json`: 4 Features (cgm, delta, short/long avg delta), Boost-Shadow, noch nicht übernommen
- Code: `plugins/aps/src/androidMain/kotlin/app/aaps/plugins/aps/`
  - `openAPSBoost/BoostRiskModel.kt`, `BoostMealModel.kt`: Scorer
  - `openAPSBoost/BoostMlFeatureBuilder.kt`: Features + Ringpuffer
  - `openAPSBoost/DetermineBasalBoost.kt` (~Zeile 1230–1400): Feature-Aufbau, Risk-Scale, Tier-Downgrade, G3-Hold
  - `openAPSBoost/OpenAPSBoostPlugin.kt`: Schritte, Schlaf, HR, INACTIVE, SMB-Historie (~Zeile 1776)
  - `openAPSBoostV5/`: Meal-Hypothese, Gates, Budget
- Kein Trainingsskript im Repo.

## Warum v13 (aus `BoostRiskModel.kt` und `hypo_risk_meta_v13_shadow.json`)

- v12 (das dosierende Modell) wurde im Juni 2026 auf 32 Nutzern aus Boosts eigener Kohorte trainiert; das Trainingsskript gibt es nicht mehr.
- v13 ist ein Refit vom September 2026 mit neu gebautem Trainer auf den OpenAPS Data Commons (oref v5–v7): 183 Nutzer, 10,9 Mio. Zyklen. Gleiche 53 Features, gleiches Label (< 70 für ≥ 15 min binnen 90 min), gleiche Hyperparameter. Leave-one-user-out-AUC 0,85 (v12: 0,83), schlechtester Nutzer 0,68.
- Zweck: auf echten Geräten prüfen, ob der Refit sich so verhält wie im Offline-Vergleich, bevor er v12 ablöst. Er dosiert nichts und rechnet auf exakt demselben Feature-Vektor, damit jeder Unterschied am Modell liegt.
- Die Skalen sind nicht vergleichbar: v13 ist auf die echte Basisrate 7,24 % kalibriert und liegt bei 42 % der Zyklen über 0,30 (v12: 6,6 %), über 0,60 bei 15 % (v12: 2,9 %). Verbessert hat sich das Ranking (gepaarte AUC +0,014). Mit v12s Schwellen würde v13 die Bremse sechsmal so oft auslösen; die gleichwertigen Schwellen sind 0,786 statt 0,30 und 0,923 statt 0,60.
- Für uns: AUC beider Modelle auf Elias' Daten vergleichen (`boost_report.py` zeigt beide). Wechsel nur mit umgerechneten Schwellen.

## Was der Diabettech-Artikel belegt (07.09.2026, „Beyond carb counting“)

- Belegt mit Zahlen: Hypo-Modell (v12 auf 32 Personen, AUC 0,85 auf den Commons, aber 0,52–0,72 bei den Nutzern selbst; Refit auf 183 Personen 0,861 vs 0,847, „real, but small“, noch nicht ausgerollt, erst eine Woche parallel); Meal-Likelihood im Shadow (feuert auf 8,8 % der Zyklen, 40,6 % gefolgt von ≥ 1,7 mmol/L Anstieg in 45 min gegen 19,6 % Grundrate, 11 Personen); Ergebnis der Gruppe ohne Ansage ~87 % TIR, < 54 im Mittel 0,9 %.
- Beschrieben ohne Zahlen, in Gebrauch: Meal-Hypothese (Idle…Recovering; Recovering bringt am meisten), Composed Brake („~90 % correct when they fire“), absolute Böden, Caps pro Mahlzeit und rollend, Schlafdetektor aus HR und Schritten mit gelernten Zeiten, Schritte, Auto-Config (insulinmehrend nur für gut Eingestellte).
- Gebaut, aber für die meisten aus: Herzfrequenz und Belastungszustände.
- Verworfen: physiologischer Zwilling (Kalman), Rise-End, Anticipatory Backout, Plateau-Detektor; die alte 8-Stufen-Leiter (V1) ersetzt.
- Geplant, nicht im Code-Stand: Fall-Modell als Bremse, persönliche Hypo-Rate nach Uhrzeit, Pre-Meal-Exercise-Modus.
- Nicht im Artikel (nur im Code): Velocity Budget, Confirm-Tranchen, Primer, Composed Floor, Post-Exercise Recovery, Post-Rescue-Regeln, Pre-Meal-Target, Insulinbedarf-Wächter, Boost-DynISF, die Namen V1/V5/V6/v12/v13.

## Modellformat und Rechnung

- JSON: `{feature_names, trees:[{feature, threshold, left, right} | {leaf}], objective:"binary"}`. Alle Splits `<=`, keine Missing-Value-Regeln.
- Rechnung: jeden Baum ablaufen (`x[f] <= t` → links), Blätter summieren, `1/(1+e^-sum)`.
- Falsche Vektorlänge → kein Score (wie Boost).

## Feature-Zuordnung (Boost → Trio)

| Boost | Trio |
|---|---|
| `cgm_mgdl` | `determination.bg` |
| `iob_iob`, `iob_basaliob`, `iob_activity`, `iob_netbasalinsulin` | `IobResult` (erstes Element von `OrefRun.iob`) |
| `iob_bolusiob` | **Boost-Definition** `max(0, iob − basaliob)`, nicht orefs `bolusiob` |
| `bg_above_target` | `bg − determination.current_target` |
| `direction_num` | aus `GlucoseStatus.shortAvgDelta`: >15 → 2, >10 → 1.5, >5 → 1, >−5 → 0, >−10 → −1, >−15 → −1.5, sonst −2 |
| `hour` | lokale Stunde |
| `sug_insulinReq` | `determination.insulinReq ?? 0` |
| `sug_COB`, `sug_eventualBG`, `sug_expectedDelta` | Determination |
| `sug_minDelta` | `min(delta, shortAvgDelta)` aus dem GlucoseStatus (Trios Swift-oref setzt `determination.minDelta` nicht) |
| `sug_TDD` | `trioCustomOrefVariables.tdd(profile:)`, der TDD von Trios Dynamic ISF (Trios Swift-oref setzt `determination.tdd` nicht) |
| `recent_smb_units_60m` | Summe SMB (`type == .bolus && isSMB`) der letzten 60 min |
| `time_since_last_smb_min` | Minuten seit letztem SMB, max. 720, ohne SMB 720 |
| `*_lag0…5` | Ringpuffer für cgm, iob, activity, eventualBG, recentSMB60, minDelta |

Ringpuffer: ein Zyklus < 4:30 min nach dem neuesten ersetzt ihn; Einträge älter als 35 min fallen raus; max. 6; fehlende Lags = aktueller Wert. Persistiert in UserDefaults `BoostShadow.ring`.

## Bekannte Abweichungen zu Boost

- `insulinReq`: Boost rechnet mit eigener `future_sens`, Trio mit oref.
- Boost rechnet nur im SMB/High-Temp-Zweig, Trio-Shadow in jedem Loop mit bg, Target und eventualBG.
- Dynamic ISF und TDD werden in AAPS und Trio verschieden berechnet → `eventualBG`, `insulinReq`, `sug_TDD` können abweichen.
- COB: AAPS `IobCobCalculator`, Trio oref `meal`.
- Bäume haben harte Schwellen: kleine Abweichungen nahe einer Schwelle können das Ergebnis kippen.

## Boost-Logik, die wir nachbauen wollen

- V1-Bremse: Skala `1 − (risk − 0.3)/0.7` ab 30 %, ab 60 % keine aggressiven Tiers.
- V1-G3-Hold: hält Nicht-UAM-SMB bei beginnendem Anstieg ohne COB; Freigabe bei `delta_accl > 10`, `bg > 160 && delta > 5` oder Meal-Modell > 0.50.
- `predictAtProjectedIob`: Risiko neu rechnen mit IOB nach geplantem SMB (V5 Phase 3).
- Aktivität/Schlaf/HR (Plugin-Ebene): Schritte 5/15/30/60 min (Telefon und Watch, Maximum), INACTIVE (`inactivitySteps`, `inactivityPct`), `SleepStateDetector` (AWAKE/PRE_SLEEP/SLEEPING), `NightWindow`, Lie-in, `HrActivityCalculator` (Karvonen, Ruhepuls). Liefert V5 `asleep`, `exerciseActive`, `inPostExerciseWindow`.
- Der frühere Trio-Schritt-Detektor (Override/TT aus Schritten) ist verworfen (2026-11-29). Stufe 3 baut Boosts eigene Logik nach.

## Dynamic ISF und V6

- Boost läuft immer mit eigenem logarithmischem DynISF (`calculateBoostIsf`, `usingDynamicIsf() = true`): `variable_sens = sensNormalTarget × (1 − (1 − scaler) × velocity)`, `scaler = ln(target/divisor + 1) / ln(bg/divisor + 1)`, BG über dem Deckel nur zu einem Drittel; ISF bei Target aus TDD (Mix 7 Tage / 24 h, auf die letzten 8 h gezogen, wenn diese < 75 % des 7-Tage-Mittels liegen), Schutz bei unplausiblem TDD (1800-Regel gegen das Profil). TDD-DynISF und Autosens nie zusammen.
- In Trio rechnet Boost nur auf orefs Ergebnis; Trios Dynamic ISF ist erlaubt und liegt näher an Boosts Trainingsdaten (dieselbe Log-Formel) als ohne. Sigmoid oder aus: `insulinReq`, `eventualBG`, ISF weichen stärker ab.
- „V6“ ist Boosts Motor-Modus, in dem V5 den SMB ersetzt (`ApsBoostV5ActiveDosing`). Caps: außerhalb der Mahlzeit-Zustände nie über V1 (in Trio: oref), im Post-Rescue-Fenster auch dort; steht im Schlaf ab. Plan: Stufe 6.

## Boost-Auto-Konfiguration: Zeitfenster

- `BoostV5AutoConfig`: Ersteinrichtung aus 14 Tagen (mindestens 7 Tage mit TDD und 1500 CGM-Werte), danach alle 7 Tage aus 28 Tagen neu; Deadband entscheidet, ob geschrieben wird; überschreibt nur Werte, die noch auf Werkseinstellung stehen.
  - HypoCaution 1.0–2.0 aus Zeit < 54 und < 70
  - Aggression nur nach unten
  - Confirmed-Cap 1.5–7.5 U: max(p90 manuelle Boli bei ≥ 10 Stück, p95 SMB)
- `TrancheThresholdDeriver`: 45 Tage, braucht V5-Bestätigungs-Episoden (erster CONFIRMED-Zyklus), Peak in 180 min ≥ 75 = groß, < 30 = klein; mindestens 15 gelabelt und 5 je Klasse; Schwelle 0.20–0.80 per Youden J. Geht nicht aus alter Historie → V5-Shadow früh starten.
- `BoostHistorySync`: holt bei Neuinstallation (48 h) 30 Tage aus Nightscout.
- Trio: Boost leitet aus V1-Boost-Dosierung ab, wir hätten nur oref-SMBs (kleiner) → SMB-p95 und Confirmed-Cap fielen niedriger aus, nicht blind übernehmen.

## Umsetzung in Trio

- `Trio/Resources/BoostModels/*.json`: im Bundle-Root, iPhone- und Watch-Target (Watch per `membershipExceptions` im pbxproj; `json` ist ein expliziter Ordner und ginge nur ganz)
- `Trio/Sources/APS/Boost/BoostTreeModel.swift`: Laden und Rechnen
- `Trio/Sources/APS/Boost/BoostFeatures.swift`: Snapshot, Ringpuffer, Trend, SMB-Historie, Vektor
- `Trio/Sources/APS/Boost/BoostShadow.swift`: Actor (iPhone und Watch); `score` → `Entry`, `apply` (Bremse + Grund-Tag), `activity`, `v5`, `risk(atIob:)`, Ringpuffer-Übergabe (`ringBuffer`, `merge`), `record` (JSONL + Ringpuffer aus Watch-Zeilen), lesen, Größe, zurücksetzen
- `BoostActivity.swift` (Stufe 3, rein), `BoostV5.swift` (Stufe 4, rein), `BoostAutoConfig.swift` (Stufe 5, rein, nur iPhone)
- Nur iPhone, `Trio/Sources/Services/Boost/`: `BoostShadow+Phone.swift` (`phoneLoop`: score → Aktivität → V5 → Bremse → Log), `BoostSensors.swift` (CoreMotion + Health), `BoostAutoConfigStore.swift` (Core Data)
- Hook iPhone: `OpenAPS.determineBasal`, nach `OrefRun.determine`, vor `processDetermination`, nur ohne Simulation: `determination = await BoostShadow.phoneLoop(...)`. Die oref-Goldens bleiben unberührt.
- Hook Watch: `WatchLoanHost+Cycle.swift` nach `runOref`: Ringpuffer aus `snapshot.boostRing` mergen, `score`, `apply` mit `snapshot.boostBrake`, Zeile mit `device: "watch"` in `DeterminationRecord.boost`; das iPhone schreibt sie in `storeDeterminations` ins JSONL. Watch ohne Aktivität und V5.
- Einstellungen in UserDefaults: `BoostShadow.brake`, `.activity`, `.useHeartRate`, `.nightStart`/`.nightEnd` (Minuten), `.hrResting`, `.hrMax`; Zustände `.ring`, `.activityMemory`, `.v5`, `.autoConfig`. Der Log-Reset löscht nur das JSONL.
- `Info.plist`: `NSMotionUsageDescription` (für `CMPedometer`, sonst Absturz); Health-Lesen fragt die Seite beim Einschalten von „Activity and Sleep“ an.
- Loop-Grund: eigene Pillen „Boost hypo: 12%“, „Boost SMB: ×1.00“ bzw. „0.6→0.3 U“, „Boost meal: 8%“, „V5: committed 0.55 U“, „V6: meal“, jeweils mit „, “ getrennt **vor dem ersten `; `**. Trio zeigt den Teil nach dem letzten `; ` als Begründung, die Teile davor als Pillen; lange Pillen brechen das Layout, deshalb kurz.
- Log: `Documents/logs/BoostShadow.jsonl`, eine Zeile pro Loop `{date, scores{hypoRisk, hypoRiskV13, mealLikely}, features{name: value}, orefSMB?, smb?, device?, activity?, v5?}`, ISO-Datum, sortierte Schlüssel. Etwa 1,6 KB pro Loop, ~0,5 MB pro Tag. Keine automatische Löschung, nur Reset auf der Boost-Seite. Watch-Zeilen kommen nach der Leihe, `entries` sortiert nach Datum.
- Auswertung: `scripts/boost_report.py BoostShadow.jsonl [--entries ns-entries.json]`.
- Prüfen ohne Xcode: Scratch-Paket (Kopie von `AlgorithmPackage/Package.swift` mit `APS/Boost` und dem Phone-Loop, Stubs für Sensoren/Core Data) mit `swift test`; `BoostSensors` und die Seite per `swiftc -typecheck` gegen das iOS-SDK mit Stubs.
- Einstellungen: `Screen.boostShadow` → `BoostShadowView` (Algorithmus → Experimentell → Boost), Suchindex in `SettingItems.algorithmItems`.
- Tests: `TrioTests/BoostShadowTests.swift`. Referenzwerte aus einem unabhängigen Python-Scorer (`boostref.py` im Session-Scratchpad):
  - falling: hypo 0.389772886234262, v13 0.7499998622825795, meal 0.752239776363427
  - zeros: hypo 0.8617392627434369

## Offene Entscheidungen

- Stufe 3 scharf: über Overrides/Temp Targets oder als Profil-Modifikator vor oref? Erst nach der Shadow-Auswertung.
- Stufe 4 scharf: V5 ersetzt orefs SMB (wie Boost) mit Caps hinter Schalter? Erst nach Wochen Shadow.
- V5 und Aktivität auch im Watch-Loop? (Watch hat eigene HR; Zustand müsste im Snapshot hin und in den Records zurück.)
- Log-Größe: irgendwann automatisch kürzen?

## Entschieden

- Stufe 2: SMB nachträglich skalieren (nach `OrefRun.determine`), nicht in der `DosingEngine`; Goldens bleiben gleich. Bremse auch im Watch-Loop, Schalter reist im Snapshot.
- Stufen 3–5 nur Shadow, bis ausgewertet (Regel oben im Plan).

## Protokoll

- 2026-11-29: Branch angelegt, Stufe 1 implementiert (nicht gebaut, nur `swiftc -parse` geprüft). Schritt-Detektor auf dem Test-Branch entfernt.
- 2026-11-29: Simulator-/Test-Build schlug fehl mit „Embedded binary's bundle identifier is not prefixed…“. Ursache: Die Trio-App hatte `DEVELOPMENT_TEAM = ""` und das Team nur für `sdk=iphoneos*`, die Watch-App immer R38MGGHZ58. Behoben in `project.pbxproj` (App-Target, Debug und Release: `DEVELOPMENT_TEAM = R38MGGHZ58`). Der Test-Branch hat denselben Fehler.
- 2026-11-29: Rest des Plans umgesetzt (nicht in Xcode gebaut): Watch-Shadow, oref-SMB im Log, Auswerteskript, Stufe 2 Bremse (Schalter, Standard aus), Stufe 3 Aktivität/Schlaf/HR als Shadow, Stufe 4 V5 als Shadow, Stufe 5 Auto-Config für die V5-Knöpfe. 20 Tests im Scratch-Paket grün. Modelle nach `Resources/BoostModels` verschoben.
- 2026-11-29: Plan um Stufe 5 (Rest der Auto-Config), Stufe 6 (V6) und Stufe 7 (alle weiteren anpassenden Funktionen, inkl. Boost-DynISF) erweitert.
- 2026-11-29: Stufe 6 (V6) gebaut: `BoostV6.swift` (Caps, Knöpfe, flacher Sensor), Naht in `BoostShadow+Phone.swift`, Max-Bolus aus den Pump-Settings in `OpenAPS.determineBasal`, Schalter `BoostShadow.v6`, Knöpfe `BoostShadow.v5.*`. V6 wirkt nur, wo oref ein SMB gab.
- 2026-11-29: Stufen 5–7 fertig gebaut (Auto-Config-Regeln, V6-Extras, alle anpassenden Boost-Teile), 38 Tests im Scratch-Paket grün. v13 bleibt Vergleich (Wechsel bräuchte neue Bremsschwellen, Boost nennt nur 0,786/0,923).

## Neue Boost-Modellversion übernehmen

1. JSON aus `app/src/main/assets/boost/` nach `Trio/Resources/BoostModels/` (Namen gleich lassen oder `BoostTreeModel.bundled` anpassen), Meta-JSON lesen: Features, Label, Horizont, Basisrate.
2. Feature-Liste mit `BoostShadow.inputs` abgleichen; neue Features dort ergänzen.
3. Referenzwerte mit `boostref.py` (Scratchpad) neu rechnen, `BoostShadowTests.parity` anpassen.
4. Neben dem alten Modell als Shadow laufen lassen, mit `boost_report.py` AUC und Kalibrierung vergleichen; bei anderer Skala Bremsschwellen neu setzen.
- 2026-11-29: Fehler gefunden: Trios Swift-oref lässt `tdd` und `minDelta` der Determination leer, dadurch waren `sug_TDD`, `sug_minDelta` und die sechs `sug_minDelta_lag` in jedem Loop 0. Jetzt aus orefs eigenen Quellen (Telefon und Watch), Test `emptyDeterminationFields`. Logzeilen davor sind für diese Features unbrauchbar.
- 2026-11-29: Watch liefert Puls, Schritte und Bewegungsart bei jedem CGM-Wert (`WatchBoostSensors`), iPhone hat eigene Bewegungsart; Regel: das Aktivere gewinnt, Inaktivität nur wenn kein Gerät Bewegung zeigt. HealthKit-Trigger auf der Watch bewusst nicht (watchOS drosselt auf ~4/h). Watch-Loop rechnet Aktivität während der Leihe. 41 Tests grün.
- 2026-11-29: Boosts Einstellungsseiten und Texte verglichen: Namen angeglichen; Fehler behoben (Aggressive Early Confirm ohne 14-Tage-TBR-Test). Boost hat kein „V5 Dosing“, sondern das Plugin „OpenAPS Boost V5“ mit „Active dosing“.
- 2026-11-29: Nachtfenster aus Health-Schlaf (`BoostAdaptive.healthNight`, `BoostSensors.learnedNight`), täglich bei der ersten lesbaren Schleife; kein Live-Schlaf-API bei Apple (Schlaf landet erst nach dem Aufwachen in Health, Fokus nicht lesbar). 42 Tests grün.
- 2026-11-29: Boost-Pille in einzelne kurze Pillen geteilt (lange Pille überlappte die nächste Zeile). Hauptschalter „Boost“ (`BoostShadow.enabled`, Standard an): aus = Boost läuft nicht, auch nicht auf der Watch ab der nächsten Leihe.
- 2026-11-29: Insulinbedarf-Wächter: Profiländerung jetzt aus dem täglich aufgezeichneten Tages-Basal des Basalprofils (vorher fälschlich Trios abgegebenes geplantes Basal, das ständig schwankt → falsches „profileChanged“). Status auf der Seite in Klartext. 43 Tests grün.
- 2026-11-29: Boost-Einstellungen in Trio-Form umgebaut: kurze Übersicht mit Navigation zu Dosing, Activity and Sleep, Active Dosing, Auto-Config und Loop-Diagnostik. Gespeicherte Schlüssel und Dosing-Verhalten beibehalten; Xcode-Build noch offen.
- 2026-11-30: V5-Reset bei ausgesetzter Pumpe nachgezogen (Boost: Running Mode „pump disconnected“/„suspended by pump“). „Loop suspended“ hat in Trio kein Gegenstück (kein pausierter Loop wie AAPS' Running Mode; open/LGS zählen auch in AAPS nicht).
- 2026-11-30: Stufe 3/7 dosierend gebaut (vor oref, als Override), weitere Boost-Einstellungen (Advanced-Seite, Nachtmodus-Optionen), Einstellungen lenient dekodiert (reisen im Leih-Snapshot). Die Boost-Seite war inzwischen (nicht von mir) in Unterseiten aufgeteilt; neue Teile dort eingefügt.
- 2026-11-30: Boost-ISF-Shadow korrigiert: Boosts Standard (TDD aus) ist das Profil-ISF ohne BG-Kurve (velocity 0); die Log-Kurve gilt nur im TDD-Modus. Meal-/Hypo-Score für Schlafdetektor und V5 nur aus orefs Zweig „Eventual BG >= max BG“ wie in Boost (vorher blockierte ein nächtlicher Meal-Score von ~34 % das Einschlafen). 45 Tests grün.
