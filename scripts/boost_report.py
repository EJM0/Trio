#!/usr/bin/env python3
"""Report on Trio's Boost log (Settings > Algorithm > Boost > Share Log).

    python3 scripts/boost_report.py BoostShadow.jsonl [--entries entries.json]

Glucose comes from the log's own `cgm_mgdl` (one reading per loop) or, denser, from a
Nightscout export (`/api/v1/entries.json?count=...`). The label is the model's own: below
70 mg/dL for 15 minutes or more, starting within 90 minutes of the loop.
"""

import argparse
import json
from datetime import datetime, timedelta

HORIZON = timedelta(minutes=90)
LOW, SUSTAIN = 70, timedelta(minutes=15)
MAX_GAP = timedelta(minutes=11)


def parse_date(text):
    return datetime.fromisoformat(text.replace("Z", "+00:00"))


def load_log(path):
    entries = []
    with open(path) as file:
        for line in file:
            line = line.strip()
            if line:
                entry = json.loads(line)
                entry["date"] = parse_date(entry["date"])
                entries.append(entry)
    entries.sort(key=lambda e: e["date"])
    return entries


def load_glucose(entries, ns_path):
    if ns_path:
        with open(ns_path) as file:
            rows = json.load(file)
        readings = [(parse_date(r["dateString"]), r["sgv"]) for r in rows if "sgv" in r and "dateString" in r]
    else:
        readings = [(e["date"], e["features"]["cgm_mgdl"]) for e in entries]
    return sorted(set(readings))


def low_episodes(readings):
    """(start, end) of runs below 70 lasting 15 minutes or more, without a reading gap."""
    episodes, start, last = [], None, None
    for date, value in readings:
        if value < LOW and start is not None and date - last <= MAX_GAP:
            last = date
            continue
        if start is not None and last - start >= SUSTAIN:
            episodes.append((start, last))
        start, last = (date, date) if value < LOW else (None, None)
    if start is not None and last - start >= SUSTAIN:
        episodes.append((start, last))
    return episodes


def auc(scores, labels):
    """Mann-Whitney AUC, ties counted half."""
    pairs = sorted(zip(scores, labels))
    positives = sum(labels)
    negatives = len(labels) - positives
    if not positives or not negatives:
        return None
    rank_sum, i = 0.0, 0
    while i < len(pairs):
        j = i
        while j < len(pairs) and pairs[j][0] == pairs[i][0]:
            j += 1
        rank_sum += (i + j + 1) / 2 * sum(label for _, label in pairs[i:j])
        i = j
    return (rank_sum - positives * (positives + 1) / 2) / (positives * negatives)


def percentile(values, q):
    values = sorted(values)
    return values[min(len(values) - 1, int(q * len(values)))] if values else float("nan")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("log")
    parser.add_argument("--entries", help="Nightscout entries.json for the glucose")
    args = parser.parse_args()

    entries = load_log(args.log)
    if not entries:
        print("The log is empty.")
        return
    span = entries[-1]["date"] - entries[0]["date"]
    print(f"{len(entries)} loops, {entries[0]['date']:%Y-%m-%d %H:%M} to {entries[-1]['date']:%Y-%m-%d %H:%M} ({span})")

    # data checks
    print("\nData")
    watch = sum(1 for e in entries if e.get("device") == "watch")
    print(f"  watch loops: {watch}")
    tdd_zero = sum(1 for e in entries if not e["features"].get("sug_TDD"))
    print(f"  sug_TDD 0: {tdd_zero}" + ("  <- the model's second input is missing" if tdd_zero else ""))
    gaps = [(a["date"], b["date"] - a["date"]) for a, b in zip(entries, entries[1:]) if b["date"] - a["date"] > MAX_GAP]
    print(f"  gaps over 11 min: {len(gaps)}, {sum((g for _, g in gaps), timedelta())} in total")
    for start, gap in sorted(gaps, key=lambda g: -g[1])[:5]:
        print(f"    {start:%m-%d %H:%M} {gap}")
    # lag 1 should be the previous loop five minutes back
    stale_lags = sum(
        1
        for a, b in zip(entries, entries[1:])
        if timedelta(minutes=4) <= b["date"] - a["date"] <= timedelta(minutes=6)
        and abs(b["features"]["cgm_mgdl_lag1"] - a["features"]["cgm_mgdl"]) > 0.5
    )
    print(f"  lag 1 differs from the previous loop's glucose: {stale_lags}")
    smb_loops = [e for e in entries if e.get("orefSMB")]
    print(f"  loops with an oref SMB: {len(smb_loops)}, {sum(float(e['orefSMB']) for e in smb_loops):.2f} U")

    # scores
    risks = [e["scores"]["hypoRisk"] for e in entries]
    print("\nHypo risk")
    print("  p10 {:.0%}  p50 {:.0%}  p90 {:.0%}  p99 {:.0%}".format(*(percentile(risks, q) for q in (0.1, 0.5, 0.9, 0.99))))
    for threshold in (0.3, 0.6):
        share = sum(r > threshold for r in risks) / len(risks)
        print(f"  over {threshold:.0%}: {share:.1%} of loops")

    readings = load_glucose(entries, args.entries)
    episodes = low_episodes(readings)
    print(f"\nLows (< {LOW} for {SUSTAIN.seconds // 60} min or more): {len(episodes)}")

    def followed_by_low(date):
        return any(start <= date + HORIZON and end > date for start, end in episodes)

    labels = [int(followed_by_low(e["date"])) for e in entries]
    base_rate = sum(labels) / len(labels)
    print(f"  loops with a low within 90 min: {sum(labels)} ({base_rate:.1%}; Boost's training data: about 7 %)")
    score = auc(risks, labels)
    print(f"  AUC: {score:.2f} (Boost leave-one-user-out: 0.83)" if score is not None else "  AUC: needs loops with and without a low")
    if any(e["scores"].get("hypoRiskV13") is not None for e in entries):
        v13 = [e["scores"].get("hypoRiskV13") or 0 for e in entries]
        score13 = auc(v13, labels)
        if score13 is not None:
            print(f"  AUC v13: {score13:.2f}")
    print(f"  Brier: {sum((r - y) ** 2 for r, y in zip(risks, labels)) / len(labels):.3f}")

    print("\n  Calibration (predicted vs. observed)")
    for low, high in ((0, 0.1), (0.1, 0.2), (0.2, 0.3), (0.3, 0.45), (0.45, 0.6), (0.6, 1.01)):
        group = [y for r, y in zip(risks, labels) if low <= r < high]
        if group:
            mean = sum(r for r in risks if low <= r < high) / len(group)
            print(f"    {low:>4.0%}-{min(high, 1):<4.0%} {len(group):>6} loops  predicted {mean:5.1%}  observed {sum(group) / len(group):5.1%}")

    print("\n  Each low: highest risk 30-90 min before it started")
    for start, end in episodes:
        before = [e for e in entries if timedelta(minutes=30) <= start - e["date"] <= HORIZON]
        peak = max((e["scores"]["hypoRisk"] for e in before), default=None)
        nadir = min(v for d, v in readings if start <= d <= end)
        warned = "" if peak is None else ("  flagged" if peak > 0.3 else "  missed")
        risk = "no loops" if peak is None else f"{peak:.0%}"
        print(f"    {start:%m-%d %H:%M} {int((end - start).seconds / 60):>3} min, nadir {nadir:.0f}: {risk}{warned}")

    for threshold in (0.3, 0.6):
        flagged = [(e, y) for e, y in zip(entries, labels) if e["scores"]["hypoRisk"] > threshold]
        if flagged:
            hits = sum(y for _, y in flagged)
            print(f"  over {threshold:.0%}: {hits}/{len(flagged)} loops were followed by a low ({hits / len(flagged):.0%})")

    print("\nBrake (SMB x (1 - (risk - 30 %) / 70 %))")
    braked = [e for e in smb_loops if e["scores"]["hypoRisk"] > 0.3]
    withheld = sum(
        float(e["orefSMB"]) - float(e["smb"]) if float(e.get("smb", e["orefSMB"])) < float(e["orefSMB"])
        else float(e["orefSMB"]) * (1 - e["scores"].get("smbScale", max(0, 1 - (e["scores"]["hypoRisk"] - 0.3) / 0.7)))
        for e in braked
    )
    total = sum(float(e["orefSMB"]) for e in smb_loops)
    print(f"  SMBs braked: {len(braked)} of {len(smb_loops)}, {withheld:.2f} U of {total:.2f} U ({withheld / total:.1%})" if total else "  no SMBs logged yet")
    if braked:
        useful = sum(followed_by_low(e["date"]) for e in braked)
        print(f"  of those, followed by a low: {useful}")
    days = max(span.total_seconds() / 86400, 1 / 24)
    print(f"  per day: {withheld / days:.2f} U")

    activity = [e for e in entries if e.get("activity")]
    if activity:
        print(f"\nActivity and sleep ({len(activity)} loops)")
        states = {}
        for e in activity:
            states[e["activity"]["classification"]["state"]] = states.get(e["activity"]["classification"]["state"], 0) + 1
        print("  " + ", ".join(f"{state} {count}" for state, count in sorted(states.items(), key=lambda s: -s[1])))
        asleep = sum(1 for e in activity if e["activity"]["sleep"] == "sleeping")
        print(f"  sleeping: {asleep / len(activity):.0%} of loops")
        with_hr = sum(1 for e in activity if e["activity"].get("heartRate") is not None)
        print(f"  loops with heart rate: {with_hr / len(activity):.0%}")
        inactive = [e for e in activity if e["activity"]["classification"]["state"] == "INACTIVE"]
        if inactive:
            lows = sum(followed_by_low(e["date"]) for e in inactive)
            print(f"  INACTIVE (profile up) loops followed by a low: {lows} of {len(inactive)}")

    v5 = [e for e in entries if e.get("v5")]
    if v5:
        print(f"\nV5 meal detection ({len(v5)} loops)")
        sessions = [e for e in v5 if e["v5"].get("sessionStarted")]

        def rise_after(date, minutes=180):
            start = next((v for d, v in readings if d >= date), None)
            later = [v for d, v in readings if date <= d <= date + timedelta(minutes=minutes)]
            return (max(later) - start) if later and start is not None else None

        # Boost's own labels for a confirm: a rise of 75 mg/dL or more in 3 hours is a meal, under 30 is not
        meal, unclear, false_alarm = [], [], []
        for e in sessions:
            rise = rise_after(e["date"])
            (meal if rise is not None and rise >= 75 else false_alarm if rise is not None and rise < 30 else unclear).append((e, rise))
        print(f"  sessions: {len(sessions)}: {len(meal)} meals (rise 75 or more), {len(unclear)} unclear (30-75), {len(false_alarm)} false alarms (under 30)")

        # meal-like rises in the glucose: 60 mg/dL or more within 90 minutes from a local low, at most one per 2 hours
        rises, last = [], None
        for i, (d, v) in enumerate(readings):
            if last and d - last < timedelta(hours=2):
                continue
            ahead = [(t, x) for t, x in readings[i:i + 20] if t - d <= timedelta(minutes=90)]
            if not ahead or max(x for _, x in ahead) - v < 60:
                continue
            # the rise starts at the last low point before the peak
            peak = max(range(len(ahead)), key=lambda k: ahead[k][1])
            low = min(x for _, x in ahead[:peak + 1])
            start = [t for t, x in ahead[:peak + 1] if x == low][-1]
            if last and start - last < timedelta(hours=2):
                continue
            rises.append(start)
            last = start
        caught = [r for r in rises if any(timedelta(minutes=-15) <= e["date"] - r <= timedelta(minutes=60) for e in sessions)]
        print(f"  meal-like rises in the glucose (60 or more in 90 min): {len(rises)}, caught by V5: {len(caught)}")
        delays = sorted(min((e["date"] - r).total_seconds() / 60 for e in sessions
                            if timedelta(minutes=-15) <= e["date"] - r <= timedelta(minutes=60)) for r in caught)
        if delays:
            print(f"  minutes from the start of the rise to V5's confirm: median {delays[len(delays) // 2]:.0f}")
        missed = [r for r in rises if r not in caught]
        for r in missed[:10]:
            print(f"    missed {r:%m-%d %H:%M}, rise {rise_after(r, 90):+.0f} mg/dL")

        print("  each session: rise in 3 h, what V5 would give over oref in 3 h, a low within 4 h")
        for e in sessions:
            window = [x for x in v5 if e["date"] <= x["date"] <= e["date"] + timedelta(hours=3)]
            extra = sum(x["v5"]["wouldDose"] - float(x.get("orefSMB") or 0) for x in window)
            rise = rise_after(e["date"])
            low = any(start <= e["date"] + timedelta(hours=4) and end > e["date"] for start, end in episodes)
            print(f"    {e['date']:%m-%d %H:%M} {e['v5']['state']:<9} rise {rise if rise is None else f'{rise:+.0f}':>5}, "
                  f"V5 {extra:+.2f} U{'  LOW AFTER' if low else ''}")

        would = sum(e["v5"]["wouldDose"] for e in v5)
        oref = sum(float(e.get("orefSMB") or 0) for e in v5)
        print(f"  over all loops: V5 would give {would:.2f} U vs oref SMB {oref:.2f} U")
        extra = [(e, e["v5"]["wouldDose"] - float(e.get("orefSMB") or 0)) for e in v5]
        risky = [(e, x) for e, x in extra if x > 0 and followed_by_low(e["date"])]
        print(f"  loops where V5 gives more and a low followed: {len(risky)}, {sum(x for _, x in risky):.2f} U extra")

    v6 = [e for e in entries if e.get("v6")]
    if v6:
        given = sum(float(e.get("smb") or 0) for e in v6)
        oref = sum(float(e.get("orefSMB") or 0) for e in v6)
        print(f"\nV6 (V5 dosing, {len(v6)} loops): gave {given:.2f} U where oref gave {oref:.2f} U")
        notes = {}
        for e in v6:
            notes[e["v6"]] = notes.get(e["v6"], 0) + 1
        print("  " + ", ".join(f"{note} {count}" for note, count in sorted(notes.items(), key=lambda n: -n[1])))
        more = [e for e in v6 if float(e.get("smb") or 0) > float(e.get("orefSMB") or 0)]
        lows = [e for e in more if followed_by_low(e["date"])]
        print(f"  loops above oref: {len(more)}, followed by a low: {len(lows)}")

    trio = [e for e in entries if e.get("trio")]
    if trio:
        print(f"\nTrio settings and Boost's ISF ({len(trio)} loops)")
        modes = {}
        for e in trio:
            modes.setdefault(e["trio"]["dynamicISF"], []).append(e)
        for mode, group in modes.items():
            ratios = [e["trio"]["boostISF"] / e["trio"]["isf"] for e in group if e["trio"].get("isf") and e["trio"].get("boostISF")]
            labels_mode = [int(followed_by_low(e["date"])) for e in group]
            score_mode = auc([e["scores"]["hypoRisk"] for e in group], labels_mode)
            ratio = f", Boost ISF / Trio ISF median {percentile(ratios, 0.5):.2f}" if ratios else ""
            print(f"  Dynamic ISF {mode}: {len(group)} loops{ratio}" + (f", AUC {score_mode:.2f}" if score_mode else ""))

    adaptive = [e for e in entries if e.get("adaptive")]
    if adaptive:
        print(f"\nStage 7 ({len(adaptive)} loops)")
        four = [(e["adaptive"]["fourColumnSustained"], int(followed_by_low(e["date"]))) for e in adaptive if e["adaptive"].get("fourColumnSustained") is not None]
        if four:
            score4 = auc([f for f, _ in four], [y for _, y in four])
            print(f"  4-column model AUC: {score4:.2f}" if score4 else "  4-column model: needs loops with and without a low")
        night = sum(1 for e in adaptive if e["adaptive"].get("nightModeBlocked"))
        rebound = [e for e in adaptive if e["adaptive"].get("reboundScale") is not None]
        print(f"  night mode would stop the SMB on {night} loops, the rebound scale reduce it on {len(rebound)}")
        premeal = sum(1 for e in adaptive if e["adaptive"].get("preMealTarget"))
        recovery = sum(1 for e in adaptive if e["adaptive"].get("recoveryTarget"))
        print(f"  pre-meal target on {premeal} loops, recovery target on {recovery}")

    adjusted = [e for e in entries if e.get("adjustment")]
    if adjusted:
        print(f"\nStages 3 and 7 in oref ({len(adjusted)} loops)")
        reasons = {}
        for e in adjusted:
            reasons[e["adjustment"]["reason"]] = reasons.get(e["adjustment"]["reason"], 0) + 1
        for reason, count in sorted(reasons.items(), key=lambda r: -r[1])[:10]:
            print(f"  {reason}: {count}")
        raised = [e for e in adjusted if e["adjustment"]["percent"] > 100 or (e["adjustment"].get("target") or 999) < 90]
        lows = sum(followed_by_low(e["date"]) for e in raised)
        print(f"  loops with more insulin (profile over 100 % or a low target): {len(raised)}, followed by a low: {lows}")


if __name__ == "__main__":
    main()
