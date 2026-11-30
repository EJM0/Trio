#!/usr/bin/env python3
"""Report on Trio's Boost cycle log (Documents/logs/BoostCycles.jsonl on the iPhone, phone and watch loops).

    python3 scripts/boost_report.py BoostCycles.jsonl [--entries entries.json]

Glucose comes from the log (one reading per loop) or, denser, from a Nightscout export
(`/api/v1/entries.json?count=...`). A low is below 70 mg/dL for 15 minutes or more, as Boost's
hypo model is trained on; "followed by a low" means one starting within 90 minutes.
"""

import argparse
import json
import re
from collections import Counter
from datetime import datetime, timedelta

HORIZON = timedelta(minutes=90)
LOW, SUSTAIN = 70, timedelta(minutes=15)
MAX_GAP = timedelta(minutes=11)
MEAL_STATES = ("confirmed", "committed")


def parse_date(text):
    return datetime.fromisoformat(text.replace("Z", "+00:00"))


def load_log(path):
    entries = []
    with open(path) as file:
        for line in file:
            if line.strip():
                entry = json.loads(line)
                entry["t"] = parse_date(entry["t"])
                entries.append(entry)
    return sorted(entries, key=lambda e: e["t"])


def load_glucose(entries, ns_path):
    if ns_path:
        with open(ns_path) as file:
            rows = json.load(file)
        readings = [(parse_date(r["dateString"]), r["sgv"]) for r in rows if "sgv" in r and "dateString" in r]
    else:
        readings = [(e["t"], e["bg"]) for e in entries]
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


def meal_rises(readings):
    """Starts of meal-like rises: 60 mg/dL or more within 90 minutes from the last low point, one per 2 hours."""
    rises, last = [], None
    for i, (d, v) in enumerate(readings):
        if last and d - last < timedelta(hours=2):
            continue
        ahead = [(t, x) for t, x in readings[i:i + 20] if t - d <= timedelta(minutes=90)]
        if not ahead or max(x for _, x in ahead) - v < 60:
            continue
        peak = max(range(len(ahead)), key=lambda k: ahead[k][1])
        low = min(x for _, x in ahead[:peak + 1])
        start = [t for t, x in ahead[:peak + 1] if x == low][-1]
        if last and start - last < timedelta(hours=2):
            continue
        rises.append(start)
        last = start
    return rises


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("log")
    parser.add_argument("--entries", help="Nightscout entries.json for the glucose")
    args = parser.parse_args()

    entries = load_log(args.log)
    if not entries:
        print("The log is empty.")
        return
    span = entries[-1]["t"] - entries[0]["t"]
    days = max(span.total_seconds() / 86400, 1 / 24)
    print(f"{len(entries)} loops, {entries[0]['t']:%Y-%m-%d %H:%M} to {entries[-1]['t']:%Y-%m-%d %H:%M} ({span})")

    print("\nData")
    print("  " + ", ".join(f"{k} {v}" for k, v in Counter(e["device"] for e in entries).most_common()))
    print("  " + ", ".join(f"{k} {v}" for k, v in Counter(e["mode"] for e in entries).most_common()))
    gaps = [(a["t"], b["t"] - a["t"]) for a, b in zip(entries, entries[1:]) if b["t"] - a["t"] > MAX_GAP]
    print(f"  gaps over 11 min: {len(gaps)}, {sum((g for _, g in gaps), timedelta())} in total")
    for start, gap in sorted(gaps, key=lambda g: -g[1])[:5]:
        print(f"    {start:%m-%d %H:%M} {gap}")

    readings = load_glucose(entries, args.entries)
    values = [v for _, v in readings]
    episodes = low_episodes(readings)
    print("\nGlucose")
    print(f"  in range 70-180: {sum(70 <= v <= 180 for v in values) / len(values):.1%}, "
          f"below 70: {sum(v < 70 for v in values) / len(values):.1%}, below 54: {sum(v < 54 for v in values) / len(values):.1%}, "
          f"above 250: {sum(v > 250 for v in values) / len(values):.1%}")
    print(f"  lows (< {LOW} for {SUSTAIN.seconds // 60} min or more): {len(episodes)}, {len(episodes) / days:.2f} a day")

    def followed_by_low(date):
        return any(start <= date + HORIZON and end > date for start, end in episodes)

    labels = [int(followed_by_low(e["t"])) for e in entries]

    scored = [(e, y) for e, y in zip(entries, labels) if e.get("hypoRisk") is not None]
    print(f"\nHypo risk ({len(scored)} loops with a score)")
    if scored:
        risks = [e["hypoRisk"] for e, _ in scored]
        print("  p10 {:.0%}  p50 {:.0%}  p90 {:.0%}  p99 {:.0%}".format(*(percentile(risks, q) for q in (0.1, 0.5, 0.9, 0.99))))
        score = auc(risks, [y for _, y in scored])
        print(f"  AUC: {score:.2f} (Boost leave-one-user-out: 0.83)" if score is not None else "  AUC: needs loops with and without a low")
        print("  calibration (predicted vs. observed)")
        for low, high in ((0, 0.1), (0.1, 0.2), (0.2, 0.3), (0.3, 0.45), (0.45, 0.6), (0.6, 1.01)):
            group = [(e["hypoRisk"], y) for e, y in scored if low <= e["hypoRisk"] < high]
            if group:
                print(f"    {low:>4.0%}-{min(high, 1):<4.0%} {len(group):>6} loops  predicted "
                      f"{sum(r for r, _ in group) / len(group):5.1%}  observed {sum(y for _, y in group) / len(group):5.1%}")
        print("  each low: highest risk 30-90 min before it started, and the SMB given then")
        for start, end in episodes:
            before = [e for e in entries if timedelta(minutes=30) <= start - e["t"] <= HORIZON]
            peak = max((e["hypoRisk"] for e in before if e.get("hypoRisk") is not None), default=None)
            smb = sum(e["smb"] for e in before)
            nadir = min(v for d, v in readings if start <= d <= end)
            risk = "no score" if peak is None else f"{peak:.0%}{'  flagged' if peak > 0.3 else '  missed'}"
            print(f"    {start:%m-%d %H:%M} {int((end - start).seconds / 60):>3} min, nadir {nadir:.0f}: {risk}, SMB {smb:.2f} U")

    print("\nDosing")
    base = sum(e["baseSMB"] for e in entries)
    given = sum(e["smb"] for e in entries)
    v5 = sum(e["v5Dose"] for e in entries)
    print(f"  first pass SMB {base / days:.2f} U a day, delivered {given / days:.2f} U a day, V5 {v5 / days:.2f} U a day")
    more = [e for e in entries if e["v5Dose"] > e["baseSMB"] + 0.05]
    lows_after = [e for e in more if followed_by_low(e["t"])]
    print(f"  loops where V5 gives more than the first pass: {len(more)}, followed by a low: {len(lows_after)} "
          f"({sum(e['v5Dose'] - e['baseSMB'] for e in lows_after):.2f} U extra)")
    gates = Counter(e["hardGate"] for e in entries if e.get("hardGate"))
    if gates:
        print("  V5 hard gates: " + ", ".join(f"{g} {c}" for g, c in gates.most_common(8)))
    tags = Counter()
    for e in entries:
        text = e.get("boost", "")
        for pattern, name in (
            (r"nightMode\(SMB suppressed\)", "night mode stopped the SMB"),
            (r"V6 suppressed \(SLEEPING\)", "V6 off: asleep"),
            (r"V6 override skipped \(Boost inactive: night", "V6 off: night"),
            (r"V6 override skipped \(Boost inactive: morning", "V6 off: lie-in"),
            (r"V6 suppressed \(cumulative", "V6 off: 60-min cap"),
            (r"V6 suppressed \(SMB off", "V6 off: SMB off"),
            (r"non-meal-capped", "capped outside a meal"),
            (r"post-rescue-capped", "capped after a low"),
            (r"brake-floor applied", "composed floor"),
            (r"primer=tbr,", "primer by temp basal"),
            (r"primer=bolus", "primer by bolus"),
            (r"tranche=", "confirm tranche"),
            (r"withheld \(still in", "SMB interval"),
        ):
            if re.search(pattern, text):
                tags[name] += 1
    if tags:
        print("  " + ", ".join(f"{t} {c}" for t, c in tags.most_common()))

    print("\nV5 meal detection")
    states = Counter(e["v5State"] for e in entries)
    print("  " + ", ".join(f"{s} {c}" for s, c in states.most_common()))
    confirms = [b for a, b in zip(entries, entries[1:]) if b["v5State"] in MEAL_STATES and a["v5State"] not in MEAL_STATES]
    rises = meal_rises(readings)

    def confirm_near(r):
        return [c for c in confirms if timedelta(minutes=-15) <= c["t"] - r <= timedelta(minutes=60)]

    caught = [r for r in rises if confirm_near(r)]
    print(f"  meal-like rises (60 or more in 90 min): {len(rises)}, caught by V5: {len(caught)}")
    delays = sorted(min((c["t"] - r).total_seconds() / 60 for c in confirm_near(r)) for r in caught)
    if delays:
        print(f"  minutes from the start of the rise to V5's confirm: median {delays[len(delays) // 2]:.0f}")
    for r in [r for r in rises if r not in caught][:10]:
        print(f"    missed {r:%m-%d %H:%M}")
    false = [c for c in confirms if not any(timedelta(minutes=-60) <= c["t"] - r <= timedelta(minutes=15) for r in rises)]
    print(f"  confirms without a meal-like rise: {len(false)} of {len(confirms)}")
    for c in false[:10]:
        print(f"    {c['t']:%m-%d %H:%M} bg {c['bg']:.0f}, score {c['v5Score']:.2f}{'  LOW AFTER' if followed_by_low(c['t']) else ''}")

    sensed = [e for e in entries if e.get("exercise") is not None]
    if sensed:
        print(f"\nActivity and sleep ({len(sensed)} loops)")
        print("  " + ", ".join(f"{s} {c}" for s, c in Counter(e["exercise"] for e in sensed).most_common()))
        print("  sleep: " + ", ".join(f"{s} {c}" for s, c in Counter(e.get("sleepState") for e in sensed).most_common()))
        by_hour = Counter(e["t"].astimezone().hour for e in sensed if e.get("asleep"))
        hours = Counter(e["t"].astimezone().hour for e in sensed)
        print("  asleep by hour: " + " ".join(f"{h:02d}:{by_hour[h] / hours[h]:.0%}" for h in sorted(hours)))
        with_hr = sum(1 for e in sensed if (e.get("heartRate") or 0) > 0)
        print(f"  loops with heart rate: {with_hr / len(sensed):.0%}; step sources "
              + ", ".join(f"{s} {c}" for s, c in Counter(e.get("stepSource") for e in sensed).most_common())
              + "; heart rate sources "
              + ", ".join(f"{s} {c}" for s, c in Counter(e.get("hrSource") for e in sensed).most_common()))
        post = sum(1 for e in sensed if e.get("postExercise"))
        print(f"  post-exercise window: {post / len(sensed):.0%} of loops")
        raised = [e for e in sensed if (e.get("activityProfilePercent") or 100) > 100]
        print(f"  inactivity raise would apply: {len(raised)} loops, followed by a low: {sum(followed_by_low(e['t']) for e in raised)}")


if __name__ == "__main__":
    main()
