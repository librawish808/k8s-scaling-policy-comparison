#!/usr/bin/env python3
"""Summarize one web traffic run (standard library only).

usage: analyze.py <result.json> [watch.txt]

Prints a Markdown summary:
  - per service and phase: requests, achieved req/s, p95, p99, error rate, dropped, SLO verdict for the spike phase
  - spike p95 over all services
  - from the watch log: Pod counts over time (max, seconds to reach it), Pod-seconds, Pending samples, restarts,
    peak PostgreSQL CPU
"""
import datetime as dt
import json
import re
import sys

PHASES = ["normal", "ramp", "spike", "recovery"]


def metric(m, name, field):
    v = m.get(name, {}).get("values", {})
    return v.get(field)


def fmt(x, digits=1):
    return "-" if x is None else f"{x:.{digits}f}"


def main():
    data = json.load(open(sys.argv[1], encoding="utf-8"))
    m = data["metrics"]
    cfg = data.get("test_config", {})
    prof = cfg.get("profile", {})
    sec = prof.get("seconds", {})
    starts = cfg.get("phase_start_seconds", {})
    limits = {k: v["p95LimitMs"] for k, v in cfg.get("services", {}).items()}
    start_ms = cfg.get("start_ms")

    print(f"## {prof.get('name', '?')}")
    if start_ms:
        t0 = dt.datetime.fromtimestamp(start_ms / 1000, dt.timezone.utc)
        print(f"- k6 start (UTC): {t0:%Y-%m-%d %H:%M:%S}, spike starts at +{starts.get('spike')}s")
    print()
    print("| service | phase | requests | req/s | p95 ms | p99 ms | error rate | dropped | spike SLO |")
    print("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |")
    verdicts = {}
    for key in prof.get("services", {}):
        for ph in PHASES:
            d = f"http_req_duration{{service:{key},phase:{ph}}}"
            if d not in m:
                continue
            count = metric(m, d, "count") or 0
            p95 = metric(m, d, "p(95)")
            p99 = metric(m, d, "p(99)")
            err = metric(m, f"http_req_failed{{service:{key},phase:{ph}}}", "rate")
            drop = metric(m, f"dropped_iterations{{service:{key},phase:{ph}}}", "count") or 0
            rps = count / sec[ph] if sec.get(ph) else None
            verdict = ""
            if ph == "spike":
                ok = p95 is not None and p95 < limits.get(key, 0) and (err or 0) == 0 and drop == 0
                verdict = "PASS" if ok else "FAIL"
                verdicts[key] = verdict
            print(f"| {key} | {ph} | {count:.0f} | {fmt(rps)} | {fmt(p95)} | {fmt(p99)} | {fmt(err, 4)} | {drop:.0f} | {verdict} |")
    print()
    print(f"- spike p95, all services: {fmt(metric(m, 'http_req_duration{phase:spike}', 'p(95)'))} ms")
    print(f"- spike verdicts: {verdicts}")

    if len(sys.argv) < 3:
        return
    rows = []
    day = dt.datetime.fromtimestamp(start_ms / 1000, dt.timezone.utc).date() if start_ms else None
    for line in open(sys.argv[2], encoding="utf-8"):
        tm = line[:8]
        ready = dict(re.findall(r"(a|b|c|pg)=(\d+),p\d+", line))
        pend = sum(int(x) for x in re.findall(r"=\d+,p(\d+),", line))
        rst = {k: int(v) for k, v in re.findall(r"(a|b|c|pg)=\d+,p\d+,o\d+,r(\d+)", line)}
        pgcpu = re.search(r"top .*pg=(\d+)m", line)
        if not ready or day is None:
            continue
        t = dt.datetime.combine(day, dt.time.fromisoformat(tm), dt.timezone.utc)
        rows.append((t, {k: int(v) for k, v in ready.items()}, pend, rst, int(pgcpu.group(1)) if pgcpu else 0))
    if not rows or not start_ms:
        return
    t0 = dt.datetime.fromtimestamp(start_ms / 1000, dt.timezone.utc)
    end = t0 + dt.timedelta(seconds=sum(sec.values()))
    print()
    print("| service | max ready Pods | first reached (s after ramp start / spike start) | Pod-seconds during test | restarts at end |")
    print("| --- | ---: | --- | ---: | ---: |")
    for key in ["a", "b", "c"]:
        mx, first, podsec, prev = 0, None, 0.0, None
        for t, ready, _, _, _ in rows:
            n = ready.get(key, 0)
            if prev and t0 <= prev[0] <= end:
                podsec += prev[1] * (t - prev[0]).total_seconds()
            prev = (t, n)
            if t0 <= t <= end and n > mx:
                mx, first = n, t
        if first:
            r = (first - t0).total_seconds() - starts.get("ramp", 0)
            s = (first - t0).total_seconds() - starts.get("spike", 0)
            when = f"{r:+.0f} / {s:+.0f}"
        else:
            when = "-"
        print(f"| {key} | {mx} | {when} | {podsec:.0f} | {rows[-1][3].get(key, 0)} |")
    print()
    print(f"- Pending samples during test: {sum(r[2] for r in rows if t0 <= r[0] <= end)}")
    print(f"- PostgreSQL CPU peak (5 s samples): {max(r[4] for r in rows)}m")


if __name__ == "__main__":
    main()
