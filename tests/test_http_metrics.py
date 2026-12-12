"""Tests for privacy-safe Prometheus metrics endpoint and middleware."""

from __future__ import annotations

from unittest.mock import patch

from fastapi.testclient import TestClient

from src import http_metrics
from src.server import app


class _FakeRedis:
    def __init__(self) -> None:
        self._sets: dict[str, set[str]] = {}

    def pfadd(self, key: str, *values: str) -> int:
        s = self._sets.setdefault(key, set())
        before = len(s)
        s.update(values)
        return 1 if len(s) > before else 0

    def expire(self, key: str, ttl: int) -> bool:
        return True

    def pfcount(self, *keys: str) -> int:
        union: set[str] = set()
        for k in keys:
            union.update(self._sets.get(k, set()))
        return len(union)


def test_render_prometheus_emits_dau_and_http_metrics() -> None:
    rc = _FakeRedis()
    with patch.object(http_metrics, "_dau_cache_ts", 0.0), patch.object(
        http_metrics, "_dau_cache_val", {}
    ):
        from src.usage_stats import record_active

        record_active(rc, "app", "id:user-a")
        record_active(rc, "sms", "sms:+15550001111")
        http_metrics.record("/api/chat", "POST", 200, 0.12)
        body = http_metrics.render_prometheus(rc)

    assert "sobriety_active_users_today 2" in body
    assert "sobriety_active_users_7d 2" in body
    assert "sobriety_active_users_30d 2" in body
    assert 'sobriety_active_users_channel_today{channel="app"} 1' in body
    assert 'sobriety_active_users_channel_today{channel="web"} 0' in body
    assert 'sobriety_active_users_channel_today{channel="sms"} 1' in body
    assert 'sobriety_http_requests_total{route="/api/chat",method="POST",status_class="2xx"}' in body
    assert "user-a" not in body
    assert "15550001111" not in body


def test_internal_metrics_endpoint_and_middleware() -> None:
    rc = _FakeRedis()
    with patch("src.server.get_redis_client", return_value=rc), patch.object(
        http_metrics, "_dau_cache_ts", 0.0
    ), patch.object(http_metrics, "_dau_cache_val", {}):
        client = TestClient(app)
        # Hit an unknown path with sensitive query params to ensure no PII/query leaks.
        r404 = client.get("/api/nonexistent-probe?lat=47.6&lng=-122.3")
        assert r404.status_code == 404

        resp = client.get("/internal/metrics")
        assert resp.status_code == 200
        assert "text/plain" in resp.headers["content-type"]
        text = resp.text
        assert "sobriety_active_users_today 0" in text
        assert 'route="unmatched"' in text
        assert "47.6" not in text
        assert "nonexistent-probe" not in text
