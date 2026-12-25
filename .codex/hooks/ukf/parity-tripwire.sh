#!/usr/bin/env bash
# TRIPWIRE (local, fork-only, non-blocking): editing the smoothing path fires a reminder of the
# three parity layers and the definitive validation method. Per-call green ≠ production-faithful.
source "$(dirname "$0")/_lib.sh"

file="$(hook_file)"; [[ -z "$file" ]] && ok
case "$file" in
  *GlucoseSmoothing/Sources/*|*GlucoseBucketing.swift|*UnscentedKalmanFilter.swift|*FetchGlucoseManager.swift|*InMemoryGlucoseValue.swift) ;;
  *) ok ;;
esac
remind "You're editing the Adaptive Smoothing path. Before it goes on a dosing phone:
  1. Per-call: the core matches the AAPS Kotlin golden vectors (swift test --package-path GlucoseSmoothing).
  2. Persistence: reuse the single sharedSmoother across cycles, never a fresh instance.
  3. Input: newest-first, only the readings after the newest gap of 12 min or more or the newest 38.
  4. REVIEW.md item 16: a rolling per-cycle replay of real history through the Swift code.
Per-call tests alone will not catch a persistence bug."
