"""Unit test for daily reading SMS reply/meeting nudge formatting."""

import datetime as dt
import json

from src.sms_subscriptions import format_daily_reading_sms


def test_daily_reading_sms_includes_reply_and_meeting_nudge(tmp_path):
    target_date = dt.date(2026, 12, 5)
    leap_doy = (dt.date(2024, target_date.month, target_date.day) - dt.date(2024, 1, 1)).days + 1
    manifest = {
        "blocks": [
            {
                "physical_page": 6 + leap_doy,
                "text": "December 5 Serenity is built one day at a time.",
            }
        ]
    }
    (tmp_path / "daily-reflections.json").write_text(json.dumps(manifest), encoding="utf-8")

    msg = format_daily_reading_sms(
        "daily-reflections",
        target_date=target_date,
        manifests_dir=str(tmp_path),
        include_reply_prompt=True,
    )
    assert msg is not None
    assert "Reply with a question about today's reading" in msg
    assert "text 'meeting'" in msg
    assert "PAUSE" in msg and "STOP" in msg
    assert len(msg) <= 1520
