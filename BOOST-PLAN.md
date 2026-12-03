# Boost in Trio – Plan

Branch `dev-watch-cgm-trio-on-watch-boost` (Worktree `Desktop/Trio-boost`, abgezweigt von `dev-watch-cgm-trio-on-watch` @ 00a942556).
Quelle: [Diabettech/Boost](https://github.com/Diabettech/Boost) (AGPL-3.0, AndroidAPS-Fork), Stand c1952b05f.
Hintergrund, Entscheidungen und Zuordnungen: `BOOST-MEMORY.md`.

Regel für jede Stufe: erst Shadow (rechnen, loggen, nichts dosieren), auswerten, dann hinter einem Schalter scharf schalten (Standard aus).

---

## Stufe 1 – Shadow: Modelle rechnen, nichts dosieren

- [x] Modelle unverändert übernommen: `Trio/Resources/BoostModels/` (hypo v12, hypo v13 shadow, meal; iPhone- und Watch-Target)
- [x] Tree-Scorer `BoostTreeModel` (LightGBM-JSON, Sigmoid)
- [x] Feature-Builder `BoostFeatures` mit 6-Zyklen-Ringpuffer (5-min-Raster, 35 min Verfall)
- [x] Zuordnung Trio → Boost-Features in `BoostShadow.inputs`
- [x] Hook in `OpenAPS.determineBasal` vor `processDetermination`, nur iPhone
- [x] Scores als eigener Teil im Loop-Grund (Tag-Chip im Loop-Popup, geht nach Nightscout)
- [x] Eigene Logdatei `Documents/logs/BoostShadow.jsonl` (Scores + 53 Features pro Loop)
- [x] Einstellungen → Algorithmus → Experimentell → Boost: letzter Loop, 24-h-Kurve, Zähler, Log teilen und zurücksetzen
- [x] Suche: „Boost“, „Hypo Risk“, „Meal Likelihood“
- [x] Tests `TrioTests/BoostShadowTests.swift` (Parität zu Python-Referenz auf 1e-12, Ringpuffer, Trend, SMB-Skala, Grund-Tag)
- [ ] In Xcode bauen (Elias), Compilerfehler beheben (Boost-Kern, Phone-Loop und Seite sind per `swift build` bzw. `swiftc -typecheck` gegen iOS geprüft, die App noch nicht)
- [ ] `BoostShadowTests`, `BoostActivityTests`, `BoostV5Tests`, `BoostV6Tests`, `BoostAdaptiveTests` in Xcode grün (38/38 im Scratch-Paket auf macOS grün)
- [ ] Auf dem iPhone: Tag im Loop-Popup sichtbar, Seite zeigt Daten, Log wächst, Zurücksetzen geht
- [ ] Nightscout: Tag kommt im devicestatus `openaps.suggested.reason` an
- [ ] Parität gegen echte Boost-Werte prüfen (falls ein Boost-Nutzer Logs/NS-Daten teilt) oder gegen Python mit Features aus unserem JSONL
- [ ] Prüfen, ob `sug_TDD` bei Elias gefüllt ist (sonst 0 → für das Modell „TDD 0“)
- [x] Shadow auch im Watch-Loop: Boost-Kern und Modelle im Watch-Target, Rechnung nach `OrefRun.run` in `WatchLoanHost+Cycle.swift`, Tag im Grund, Ringpuffer kommt im Snapshot (`boostRing`), die Zeile reist im `DeterminationRecord.boost` zurück und landet in `BoostShadow.jsonl` (`device: "watch"`)
- [x] oref-SMB und gegebenen SMB pro Zeile loggen (`orefSMB`, `smb`)
- [ ] Auf der Watch prüfen: Tag im Watch-Loop-Grund, Zeilen nach der Leihe im iPhone-Log
- [ ] 1–2 Wochen Daten sammeln
- [x] Auswerteskript `scripts/boost_report.py` (JSONL, optional Nightscout-entries.json): Datenchecks, Verteilung, Tiefs < 70 ≥ 15 min binnen 90 min, AUC, Brier, Kalibrierung, Risiko vor jedem Tief, Bremskosten, Aktivität, V5
- [ ] Skript auf Elias' Log laufen lassen
- [ ] Entscheidung: Stufe 2 ja/nein, Schwellen übernehmen oder anpassen
- [ ] Commit (wenn Elias es sagt)

## Stufe 2 – Hypo-Modell als reine Bremse

Boost V1: SMB × `1 − (risk − 0.3) / 0.7` ab 30 % Risiko, ab 60 % ohne aggressive Tiers (Trio hat keine Tiers, also nur die Skala).

- [x] Schalter „Hypo Brake“ auf der Boost-Seite (Standard aus), UserDefaults `BoostShadow.brake` statt `TrioSettings` (ein Bool, Boost-eigen)
- [x] Greift nach oref: `determination.units` × Skala, auf `bolusIncrement` **abgerundet**, nie über oref; Temp-Basal bleibt orefs
- [x] Fehlerfall: kein Modell / kein Score → keine Änderung
- [x] Grund-Tag zeigt „Boost: hypo 65% SMB 0.6→0.3 U“, wenn gebremst
- [x] Watch-Loop: Bremse gilt dort auch; der Schalterstand reist im Snapshot (`boostBrake`), gilt also ab der nächsten Leihe
- [x] Tests: Skalierung, Rundung, nie > oref, Schalter aus = unverändert
- [x] Seite zeigt „Brake Would Withhold“ bzw. „SMB Withheld“ (24 h)
- [ ] Erst nach der Auswertung von Stufe 1 einschalten, dann scharf testen und auswerten

## Stufe 3 – Aktivität, Herzfrequenz, Schlaf (Boost-Plugin-Ebene)

In Boost nicht Teil der ML-Modelle, sondern der Plugin-Schicht vor dem Algorithmus (`OpenAPSBoostPlugin.kt`). Ändert Profil-% und Target. Ist Eingang für V5 (`asleep`, `exerciseActive`, `inPostExerciseWindow`).

- [x] Schritte 5/15/30/60 min und Tagessumme: Maximum aus `CMPedometer` (iPhone) und Health (mit Watch-Schritten), `BoostSensors`
- [x] INACTIVE (60 min < 500 Schritte → 130 %), nicht im Nachtfenster, nicht beim Ausschlafen, nicht im Schlaf, mit HR nur bei Ruhe-Evidenz
- [x] Schlaf: `SleepStateDetector` portiert (AWAKE / PRE_SLEEP / SLEEPING, Drought-Regeln ohne HR, Lie-in, Boundary-Hold); **ohne** Lernen der Schlafzeiten (konfiguriertes Nachtfenster)
- [x] Herzfrequenz aus Health, Karvonen-Zonen, festgefrorener Sensor; Ruhepuls als Einstellung statt gelernt
- [x] Zustände wie Boost: ACTIVE/VIGOROUS (80 % bzw. 70 %, Target 150), RESISTANCE/STRESS (Target 160), HR_UNAVAILABLE, steps-unknown; Nachbelastungsfenster weggelassen (in Boost Standard aus)
- [x] Shadow: pro Phone-Loop in `Entry.activity` geloggt, auf der Seite angezeigt; Schalter „Activity and Sleep“ (Standard aus, fragt Bewegung & Health-Lesen an), „Classify by Heart Rate“, Nachtfenster, Ruhe-/Max-Puls
- [x] Tests (Zonen, Nachtfenster, Einschlafen mit und ohne HR, Aufwachen, Boundary, Klassifizierung)
- [x] Bewegungsart per Core Motion (iPhone und Watch, auch gesperrt lesbar): Laufen und Radfahren zählen als Belastung ohne Schritte; jede Bewegung (auch Auto) sperrt die INACTIVE-Anhebung
- [x] Watch → iPhone: bei jedem CGM-Wert (Direct to Watch weckt die App) Puls der letzten 30 min (ein Wert pro Minute), Schritte, Bewegungsart; live per `sendMessage`, sonst als neuester Application Context. iPhone nimmt das Aktivere von beiden, die Watch zählt 10 min lang
- [x] Während der Leihe rechnet der Watch-Loop Aktivität und Schlaf selbst (Einstellungen und Schlafzustand im Snapshot)
- [ ] Watch: HealthKit-Fähigkeit im Provisioning (Xcode), Erlaubnis für Puls und Bewegung auf der Watch, prüfen, dass „steps … +watch“ und Puls auf der Seite ankommen
- [ ] Später: Workout auf der Watch als Live-Puls und Ansage von Belastung (Artikel: Ansagen schlägt Erkennen)
- [ ] Auf dem iPhone: Berechtigungen, Werte plausibel (Schritte, HR bei entsperrtem Telefon, Schlaf in der Nacht)
- [ ] Wochen auswerten (Skript: Zustände, Schlafanteil, HR-Abdeckung, INACTIVE vor Tiefs)
- [ ] Danach entscheiden: scharf über Overrides/Temp Targets oder als Profil-Modifikator vor oref, je Funktion ein Schalter (Standard aus). Bewusst noch nicht gebaut: erst Shadow auswerten

## Stufe 4 – V5: Meal-Hypothese (fügt Insulin hinzu)

Einziger ML-Teil, der Insulin hinzufügt. Braucht am meisten Validierung.

- [x] Port `MealHypothesis` (Idle → Observing → Confirmed → Committed → Recovering, Session-Lock, Peak-Fenster, Fast-Confirm, Aggressive Early Confirm), `MealSignalScore`, `MealActionMultiplier`
- [x] `AggressionBudget`, Phase-3-`SafetyGates` (minGuard, maxDelta, IOB-Headroom, Post-Action-Risk mit Neubewertung des Hypo-Modells bei projiziertem IOB, Deceleration, Spike-Cap), State-Caps
- [x] Zustand über Zyklen in UserDefaults `BoostShadow.v5` (statt `V5StateStore`); Reset bei > 30 min Lücke oder Override-Wechsel
- [x] Eingänge: Hypo-Risiko und Meal-Modell (Stufe 1), Schlaf/Belastung (Stufe 3, sonst false), Mahlzeit angekündigt (COB > 0 oder manueller Bolus in 120 min)
- [x] Shadow: „V5 würde X U geben“ pro Phone-Loop in `Entry.v5`, im Grund-Tag (wenn nicht idle), auf der Seite (24 h: Sessions, V5 vs. oref-SMB)
- [x] Tests: Score-Formel, Budget/Bremsen, Mahlzeit bestätigt einmal und committet, Hard Gate, Reset
- [x] Composed Floor, Velocity Budget, Primer (mit IOB-Netting) in `BoostV5.decide`; Confirm-Tranchen in `BoostV6.Tranche`; Tranchen-Schwelle in `BoostAutoConfig.Tranche`; `InsulinNeedWatch` in Stufe 7
- [x] Entschieden: V5 nur auf dem iPhone, nicht im Watch-Loop (nach einer Leihe setzt sich der Zustand über die 30-min-Regel selbst zurück)
- [ ] Wochen auswerten (Skript: Sessions, Anstieg danach, Tiefs nach Mehrgabe)
- [x] Scharf mit Caps hinter Schalter, Standard aus: Stufe 6 (V6)

## Stufe 5 – Auto-Config (Boosts Einstellungen aus der eigenen Historie)

- [x] `BoostV5AutoConfig.compute` portiert (`BoostAutoConfig`, `BoostAutoConfigStore`): aus Trios Core Data (Glukose, Boli, TDD), erst 14 Tage, dann alle 7 Tage aus 28; setzt die Knöpfe des V5-Shadows (Hypo Caution, Aggression, Confirmed/Committed Cap, Fast-Carb, Aggressive Early Confirm); Seite zeigt Werte und „Derive Now“
- [x] Re-Derivation wie `BoostV5AutoConfigApply` (`BoostAutoConfig.redrive`): Baseline je Knopf, Verhältnis (Caps) bzw. Versatz (Aggression, Hypo Caution), höchstens 25 % pro Lauf, Rauschband für die Caps (0,47 / 0,07 U), Aggression und Hypo Caution erst bei Wiederholung, Lockern gesperrt bei < 70 über 4 % oder < 54 ab 1 %, Aggression automatisch nie über 1,0; 60-min-Cap neu aus den Caps (Erhöhung ebenso gesperrt); Primer-Decke = Committed Cap × Anteil; insulinmehrende Schalter (Aggressive Early Confirm, Velocity Floor) an erst nach zwei Fenstern, aus sofort; Primer-Weg zum Bolus erst nach zwei gut kontrollierten Fenstern; Tranchen-Schwelle nur anheben
- [x] Verlauf der Änderungen (letzte 60) auf der Seite, Mitteilung bei jeder Änderung
- [x] Von dir gesetzte Werte gewinnen immer (Knöpfe auf der Seite), Auto-Config führt ihre eigenen Werte weiter
- [x] 60-min-SMB-Summen-Cap wirkt mit V6 (Stufe 6)
- [x] Primer-Anteil und -Weg, Velocity-Floor-Schalter, Tranchen-Schwelle abgeleitet; Bolus-Cap bewusst nicht (Trios Max-Bolus gilt)
- [x] Tranchen-Schwelle (`TrancheThresholdDeriver`): Confirm-Episoden der letzten 45 Tage aus `BoostShadow.jsonl` + Glukose aus Core Data, Youden J über 0,20–0,80; der Log-Reset löscht diese Episoden
- [x] `BoostHistorySync` nicht nötig: Trio hat 90 Tage eigene Historie

## Stufe 6 – V6: V5 dosiert

In Boost ist „V6“ der Motor-Modus, in dem V5s Entscheidung den SMB ersetzt (`ApsBoostV5ActiveDosing`, Standard aus). In Trio nimmt oref die Rolle von Boosts V1 ein.

- [x] Schalter „V5 Dosing“ auf der Boost-Seite (Standard aus, Bestätigung beim Einschalten); erst nach Wochen V5-Shadow einschalten
- [x] Naht in `BoostShadow.phoneLoop`: nach oref und nach der Hypo-Bremse ersetzt V5s Dosis `determination.units`; Temp-Basal bleibt orefs
- [x] V6-Override-Caps: außerhalb von CONFIRMED/COMMITTED nie mehr als orefs (gebremster) SMB; im Post-Rescue-Fenster (Tief < 75 in 45 min) auch in Mahlzeit-Zuständen
- [x] Nur auf Loops, auf denen oref ein SMB gab: damit gelten orefs SMB-Einstellungen, Zeitplan, Override, Threshold und SMB-Intervall weiter (V5 mit `enableSmbPreChecks` = oref-SMB > 0)
- [x] Steht im Schlaf und im Nachtfenster ab (orefs SMB); Nachtfenster auch ohne „Activity and Sleep“ aus den Einstellungen
- [x] Sensorqualität: fünf gleiche Werte über ≥ 20 min → V5-Dosis × 0.7
- [x] Kein V5-Ergebnis → orefs SMB
- [x] Max IOB (V5 Phase 3), Max-Bolus der Pumpe und 60-min-SMB-Summe (Confirmed Cap + 2 × Committed Cap) hart; die 60-min-Summe begrenzt nur, was V6 über oref hinaus gibt
- [x] Knöpfe auf der Seite: Aggression, Hypo Caution, Sensitivity, Confirmed/Committed Cap (Boost-Grenzen); grau = Auto-Config, gesetzt = deins, „Use Auto-Config Values“
- [x] Watch-Loop: V6 während der Leihe aus (oref-SMB, Bremse gilt)
- [x] Grund-Tag „SMB 0.3→1.2 U … V6 meal“, Log `v6` (Grund), `smb` (gegeben)
- [x] Tests: Caps, Schlaf/Nacht, 60-min-Summe, Max-Bolus, Knöpfe, flacher Sensor (25/25 grün im Scratch-Paket)
- [ ] In Xcode bauen, auf dem iPhone mit V5 Dosing aus prüfen, dass nichts anders dosiert
- [ ] Nach der Shadow-Auswertung einschalten, erste Tage eng beobachten
- [x] Extras hinter eigenen Schaltern (wirken nur mit V5 Dosing; im Shadow als `floorWouldAdd`, `velocityBudgetWouldAdd`, `primerBolusU` geloggt): Composed Floor (nur bei 14 Tagen < 63 unter 2 % und < 70 unter 3,5 %), Velocity-Budget-Floor, Primer (Temp-Basal-Weg mit Vorrang für schützende Temps, oder Bolus), Confirm-Tranchen
- [x] V6 wirkt, wo oref bolusen darf (`orefMayBolus`: „ insulinReq “ im Grund, kein „to microbolus again“), nicht nur bei oref-SMB > 0, damit Velocity Floor und Primer greifen können; 60-min-Summe erreicht → orefs SMB

## Stufe 7 – weitere anpassende und lernende Funktionen aus Boost

Jede zuerst als Shadow (loggen, was sie täte), dann eigener Schalter, Standard aus.

- [x] **Dynamic ISF:** Boosts ISF pro Loop neben Trios geloggt (`trio.boostISF` = Boost-Standard: Profil-ISF auf Boosts Log-Kurve; `trio.boostISFTdd` = TDD-Modus mit Trios TDD, die 8-h-Gewichtung fehlt mangels 4-/8-h-Summen; Plausibilitätsschutz drin). Temp-Target-Sensitivität nicht (Trio hat eigene). Übernahme in Trio: offen, nach Auswertung
- [x] Trio-Einstellungen pro Loop im Log (`trio`: Dynamic ISF aus/log/sigmoid, Faktor, gewichteter Mittelwert, Autosens-Ratio, ISF); Report trennt danach
- [x] **Gelerntes Schlaffenster:** Sitzungen 28 Tage, ab 7 Nächten; Start ±90 min (früher nur mit HR-Feed), Ende nur später; lernt Aufwachen nur aus echtem Aufwachen
- [x] **Nachtfenster aus Health-Schlaf** (Schlafaufzeichnung der Watch): letzte 28 Nächte, Schlafblöcke über Lücken < 90 min zusammengefasst, je Nacht der längste ab 3 h, ab 7 Nächten Mittelwert von Einschlafen und Aufwachen; ersetzt das selbst gelernte Fenster, Boosts Grenzen bleiben (±90 min, Aufwachen nur später). Gelesen von der ersten Schleife am Tag, die Health lesen kann (entsperrtes iPhone)
- [x] **Gelernter Ruhepuls** (Median des p10 im Schlaf) für den Schlafdetektor, Tages-Grundpuls für die Zonen
- [x] **Mahlzeitzeiten lernen + Pre-Meal-Target** als Shadow: 60 Tage, Cluster ±45 min, ≥ 6 Sitzungen an ≥ 4 Tagen; Target 72, 45–60 min vorher, nicht nachts/Schlaf/Temp Target/Belastung/Recovery/Post-Rescue
- [x] **Nachbelastungs-Fenster:** ab 10 min Belastung, 2 h × Art (1,25 / 1,5 / 0,5), Target 144 (+10 bei Kraft) als Shadow; mit Schalter „Post-Exercise Recovery“ halbiert es V5s Budget; Wiederanstieg nach einem Tief beendet es
- [x] **Post-Rescue Rebound Scale** (Schalter, Standard aus, nur weniger Insulin); Mahlzeit-Zustands-Cap ist in V6; Tight-Ramp-Studie bewusst weggelassen (Forschungsarm)
- [x] **Nachtmodus** (Schalter, Standard aus, nur weniger Insulin): kein SMB im Nachtfenster/Schlaf unter Target + 27; V6 aus. COB/niedriges-TT-Ausnahmen (in Boost Standard aus) nicht portiert
- [x] **Aktivitätslast-Shadow:** Tagessummen aus Health (28 Tage), Grundwert = Median ohne die letzten 2 Tage (≥ 7 Tage), ±ISF-%, dazu Tagesverlauf gegen das Übliche zur Uhrzeit
- [x] **Insulinbedarf-Wächter:** täglich, 5 Tage gegen 30, 1,5 SD, Profiländerung > 15 % erkannt, Mitteilung höchstens alle 14 Tage je Richtung; Nacht-Variante nicht (bräuchte Nacht-Insulin)
- [x] **4-Spalten-Hypo-Modell** (sustained + near) im Shadow, Report zeigt seine AUC; **VWA-TDD-Shadow** bewusst weggelassen (Boost hat den Kandidaten selbst verworfen)
- [x] **Boost V1:** entschieden, nicht portieren; oref übernimmt V1s Rolle (V6-Caps an orefs SMB)
- [x] Bezeichnungen wie in Boosts Einstellungen (`core/keys/.../values/strings.xml`): „Active dosing“ (V6), „Insulin budget scale“ (nicht „Sensitivity“), „Confirmed/Committed dose cap“, „Phase-3 composed brake floor“, „Velocity-budget floor (high tail)“, „Acceleration primer“, „Primer TBR fallback“, „Confirm tranche“; Aggressive Early Confirm nur bei bestandenem 14-Tage-TBR-Test wie in Boost
- [ ] In Boost einstellbar, hier fest auf Boosts Standard: Fast-carb fast-path, Aggressive early confirm (nur Auto-Config), Cumulative SMB cap, Pre-Meal-Target (Schalter, 72, 60 min), Nachtmodus (BG-Offset 27, eigenes Fenster, aus bei COB/niedrigem TT, automatisch nach Schlaf), Post-Exercise (Stunden, Target, Skala, Mindestdauer), Schritt-Schwellen und INACTIVE-%, HR-Fenster und Stresserkennung, Schlaf-Hysteresen, Boosts DynISF-Einstellungen — auf Wunsch auf die Seite
- [ ] Stufe 3 und 7 scharf (Profil-%, Targets aus Aktivität, Pre-Meal, Recovery): erst nach der Shadow-Auswertung, dann über Trios Temp Targets/Overrides oder als oref-Eingang — entscheiden
- [x] Ablauf für neue Boost-Modellversionen in `BOOST-MEMORY.md` beschrieben (JSON tauschen, Referenzwerte mit `boostref.py` neu, Shadow vergleichen)
- [x] Statt Boosts Analyser: `scripts/boost_report.py` auf unserem JSONL (Boosts Analyser liest AAPS-Datenbanken)

## Abgleich mit Boosts Quellbaum (2026-11-30)

Behoben dabei: V6 steht unter einem Temp Target über 99 mg/dL ab wie Boost (Gate „Allow Boost with high TT“, Standard aus); in Trio auch unter einem Override mit Target über 99.

Nicht portiert, bewusst:
- [ ] V1-Stufenmotor (`DetermineBasalBoost`, `BoostV1SafetyRules`, Percent Scale, Boost Bolus/Scale/InsulinReq%, Circadian ISF): oref übernimmt V1s Rolle; optional später als Shadow „V1 würde X U geben“
- [ ] Boosts DynISF als Dosis (nur Shadow), VWA-TDD-Shadow, Tight-Ramp-Studie
- [ ] Android-Anbindung (Health Connect, HR-/Schritt-Quellenwahl, Wear): ersetzt durch HealthKit, Core Motion, Watch
- [ ] `BoostHistorySync` (30 Tage aus Nightscout): Trio hat eigene Historie; `V5StateStore`: andere Speicherung

Offen, klein:
- [x] Nachtmodus-Optionen: aus bei COB, aus bei niedrigem TT, automatisch nach Schlaf, BG-Offset einstellbar
- [ ] Insulinbedarf-Wächter, Nacht-Variante (Nacht-Insulin gegen 14 Nächte)
- [ ] Mitteilung, wenn der Puls-Feed tagsüber ausfällt (Boost: HrFeedDarkTracker)
- [ ] Kanülen-/Reservoir-Alter pro Loop ins Log (`DeviceAgeTag`, nur Auswertung)
- [x] Mehr Boost-Einstellungen: Seite „Advanced Settings“ (Schritte, Puls, Schlaf, Nachtmodus-Optionen, Recovery, Pre-Meal, V5-Rest) und BG-Offset unter Dosing
- [x] Stufe 3/7 scharf (Profil-%, Targets, Pre-Meal, Recovery-Target) hinter vier Schaltern, Standard aus

## Stufe 3/7 scharf (2026-11-30)

- [x] Vor oref (`BoostShadow.preLoop`): Aktivität, Schlaf, Recovery-Fenster, Pre-Meal-Target; Meal-Score aus dem vorigen Loop wie Boost
- [x] Anpassung als Override für oref (`TrioCustomOrefVariables.boosted`): Prozent skaliert Basal, ISF und KH-Faktor wie Boosts Profilwechsel; Target ersetzt das Profil-Target; eigener Override gewinnt immer, ein Temp Target kommt vor Boosts Targets
- [x] Schalter (Standard aus): Aktivitätsprofil und -Target, Recovery-Target, Inaktivitäts-Anhebung (+30 %, mit Bestätigung), Pre-Meal-Target (72, mit Bestätigung)
- [x] Pillen „Boost profile“, „Boost target“; Log `adjustment`; Report zählt Anpassungen und Tiefs nach mehr Insulin
- [x] Simulationen (Bolusrechner) nehmen die letzte Anpassung, ohne den Schlafdetektor weiterzuschieben
- [ ] Nur iPhone; während einer Leihe rechnet die Watch Aktivität nur als Shadow
- [ ] In Xcode bauen, je Schalter einzeln einschalten und beobachten
