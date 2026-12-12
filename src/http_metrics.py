"""Privacy-safe in-process Prometheus metrics for Sobriety Copilot.

Only tracks normalized FastAPI route templates, HTTP method, status class
(2xx/3xx/4xx/5xx), latency histograms, and aggregate Redis active-user counts.
Never inspects or emits query strings, client IPs, coordinates, or user IDs.
"""

from __future__ import annotations

import threading
import time
from collections import defaultdict
from typing import Any

from src.usage_stats import active_users

BUCKETS = (0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0, 30.0)

_lock = threading.Lock()
_req_total: dict[tuple[str, str, str], int] = defaultdict(int)
_dur_counts: dict[str, list[int]] = defaultdict(lambda: [0] * (len(BUCKETS) + 1))
_dur_sum: dict[str, float] = defaultdict(float)
_dur_total: dict[str, int] = defaultdict(int)
_in_flight = 0

_dau_cache_lock = threading.Lock()
_dau_cache_ts = 0.0
_dau_cache_val: dict[str, Any] = {}
_DAU_TTL_S = 30.0


def _esc(val: str) -> str:
    return val.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def inc_in_flight() -> None:
    global _in_flight
    with _lock:
        _in_flight += 1


def dec_in_flight() -> None:
    global _in_flight
    with _lock:
        _in_flight = max(0, _in_flight - 1)


def record(route: str, method: str, status_code: int, duration_s: float) -> None:
    status_class = f"{max(1, int(status_code) // 100)}xx"
    r = route or "unmatched"
    m = (method or "GET").upper()
    dur = max(0.0, float(duration_s))
    with _lock:
        _req_total[(r, m, status_class)] += 1
        _dur_sum[r] += dur
        _dur_total[r] += 1
        counts = _dur_counts[r]
        for idx, b in enumerate(BUCKETS):
            if dur <= b:
                counts[idx] += 1
        counts[-1] += 1  # +Inf


def _cached_dau(rc: Any) -> dict[str, Any]:
    global _dau_cache_ts, _dau_cache_val
    now = time.monotonic()
    with _dau_cache_lock:
        if _dau_cache_val and (now - _dau_cache_ts) < _DAU_TTL_S:
            return _dau_cache_val
    try:
        res = active_users(rc, 30)
        today_row = res["daily"][-1] if res.get("daily") else {}
        val = {
            "today": int(res.get("today", 0)),
            "last_7_days": int(res.get("last_7_days", 0)),
            "last_30_days": int(res.get("last_30_days", 0)),
            "app": int(today_row.get("app", 0)),
            "web": int(today_row.get("web", 0)),
            "sms": int(today_row.get("sms", 0)),
        }
    except Exception:
        val = {}
    with _dau_cache_lock:
        if val:
            _dau_cache_val = val
            _dau_cache_ts = now
        return _dau_cache_val


def render_prometheus(rc: Any) -> str:
    lines = [
        "# HELP sobriety_http_requests_total Total HTTP requests by normalized route, method, and status class.",
        "# TYPE sobriety_http_requests_total counter",
    ]
    with _lock:
        req_snap = list(_req_total.items())
        dur_routes = list(_dur_total.keys())
        dur_counts_snap = {r: list(_dur_counts[r]) for r in dur_routes}
        dur_sum_snap = {r: _dur_sum[r] for r in dur_routes}
        dur_total_snap = {r: _dur_total[r] for r in dur_routes}
        in_flight_snap = _in_flight

    for (r, m, sc), count in sorted(req_snap):
        lines.append(
            f'sobriety_http_requests_total{{route="{_esc(r)}",method="{_esc(m)}",status_class="{_esc(sc)}"}} {count}'
        )

    lines.extend([
        "# HELP sobriety_http_request_duration_seconds HTTP handler latency by normalized route.",
        "# TYPE sobriety_http_request_duration_seconds histogram",
    ])
    for r in sorted(dur_routes):
        er = _esc(r)
        counts = dur_counts_snap[r]
        for idx, b in enumerate(BUCKETS):
            lines.append(f'sobriety_http_request_duration_seconds_bucket{{route="{er}",le="{b}"}} {counts[idx]}')
        lines.append(f'sobriety_http_request_duration_seconds_bucket{{route="{er}",le="+Inf"}} {counts[-1]}')
        lines.append(f'sobriety_http_request_duration_seconds_sum{{route="{er}"}} {dur_sum_snap[r]:.6f}')
        lines.append(f'sobriety_http_request_duration_seconds_count{{route="{er}"}} {dur_total_snap[r]}')

    lines.extend([
        "# HELP sobriety_http_requests_in_flight Current in-flight HTTP requests.",
        "# TYPE sobriety_http_requests_in_flight gauge",
        f"sobriety_http_requests_in_flight {in_flight_snap}",
    ])

    dau = _cached_dau(rc)
    if dau:
        lines.extend([
            "# HELP sobriety_active_users_today Unique active Sobriety Copilot users today.",
            "# TYPE sobriety_active_users_today gauge",
            f"sobriety_active_users_today {dau['today']}",
            "# HELP sobriety_active_users_7d Unique active Sobriety Copilot users over last 7 days.",
            "# TYPE sobriety_active_users_7d gauge",
            f"sobriety_active_users_7d {dau['last_7_days']}",
            "# HELP sobriety_active_users_30d Unique active Sobriety Copilot users over last 30 days.",
            "# TYPE sobriety_active_users_30d gauge",
            f"sobriety_active_users_30d {dau['last_30_days']}",
            "# HELP sobriety_active_users_channel_today Unique active Sobriety Copilot users today by channel.",
            "# TYPE sobriety_active_users_channel_today gauge",
            f'sobriety_active_users_channel_today{{channel="app"}} {dau["app"]}',
            f'sobriety_active_users_channel_today{{channel="web"}} {dau["web"]}',
            f'sobriety_active_users_channel_today{{channel="sms"}} {dau["sms"]}',
        ])

    return "\n".join(lines) + "\n"
