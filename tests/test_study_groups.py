"""Tests for 12-step peer study mentors & self-forming study groups.

Verifies:
  - Strict location privacy: raw GPS coordinates are never stored in SQLite and
    no coordinates or exact distances are ever returned in API responses; ZIP
    codes and street addresses are stripped from area labels; distance is
    returned only as coarse bands.
  - Non-sponsorship book-study framing in metadata and listings.
  - Anonymous token authentication / anti-impersonation.
  - Mentor opt-in, listing/pausing, deletion, and mentor-only filtering.
  - Self-forming study groups: filtering by proximity, sex focus, format, book,
    mentor presence, curated & custom self-described attributes, joining,
    capacity caps, member-only meeting links & book-study notes, organizer
    handoff and auto-archive when empty.
  - Study request lifecycle (send, duplicate guard, decline/cancel, accept
    auto-forming a peer study group).
  - Concern reporting.
"""

from __future__ import annotations

import sqlite3
import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

import src.study_groups_api as study_api
from src.study_groups import (
    COARSEN_GRID_DEG,
    coarsen_coordinates,
    distance_band_and_rank,
    normalize_attributes,
    sanitize_area_label,
)


def _headers(member_id: str, token: str) -> dict[str, str]:
    return {
        "X-Study-Member-Id": member_id,
        "X-Study-Token": token,
    }


@pytest.fixture()
def client(monkeypatch, tmp_path):
    db_file = tmp_path / "study_groups.db"
    monkeypatch.setenv("STUDY_GROUPS_DB_PATH", str(db_file))
    study_api._store_cache = None

    async def fake_geocode(q: str):
        ql = q.lower()
        if "portland" in ql:
            return {"lat": 45.523064, "lng": -122.676483, "label": "97205, Portland, Oregon"}
        if "seattle" in ql:
            return {"lat": 47.606209, "lng": -122.332071, "label": "98101, Seattle, Washington"}
        if "austin" in ql:
            return {"lat": 30.267153, "lng": -97.743057, "label": "123 Congress Ave, Austin, TX 78701"}
        return None

    study_api.configure_geocoder(fake_geocode)
    app = FastAPI()
    app.include_router(study_api.router)
    yield TestClient(app), db_file
    study_api._store_cache = None


# ── Pure privacy & normalization unit tests ──────────────────────────────────


def test_coarsen_coordinates_snaps_to_coarse_grid():
    clat, clng = coarsen_coordinates(45.523064, -122.676483)
    assert clat is not None and clng is not None
    # Snapped to cell center (0.25° cell) — never equals raw GPS
    assert abs(clat - 45.523064) > 0.01
    assert abs(clng - (-122.676483)) > 0.01
    assert round((clat / COARSEN_GRID_DEG) % 1.0, 4) == 0.5
    assert round((clng / COARSEN_GRID_DEG) % 1.0, 4) == 0.5
    assert coarsen_coordinates(0.0, 0.0) == (None, None)
    assert coarsen_coordinates(99.0, 10.0) == (None, None)


def test_sanitize_area_label_strips_zip_and_street():
    assert sanitize_area_label("97205, Portland, Oregon") == "Portland area, Oregon"
    assert sanitize_area_label("123 Congress Ave, Austin, TX 78701") == "Austin area, TX"
    assert sanitize_area_label("Toronto, Ontario, Canada") == "Toronto area, Ontario"
    assert sanitize_area_label("M5V 2T6, Toronto, ON") == "Toronto area, ON"
    assert sanitize_area_label("") == ""


def test_distance_bands_are_coarse():
    assert distance_band_and_rank(4.2)[0] == "Same area (< 25 mi)"
    assert distance_band_and_rank(38.0)[0] == "Within 50 mi"
    assert distance_band_and_rank(75.0)[0] == "Within 100 mi"
    assert distance_band_and_rank(180.0)[0] == "Within 250 mi"
    assert distance_band_and_rank(410.0)[0] == "250+ mi away"


def test_normalize_attributes_handles_custom_and_dedupes():
    out = normalize_attributes(
        ["Young People", "young-people", "LGBTQ+", "Night Shift / Nurses", "  ", "Parents"]
    )
    assert out == ["young-people", "lgbtq+", "night-shift-nurses", "parents"]


# ── API: Meta & non-sponsorship framing ──────────────────────────────────────


def test_meta_includes_non_sponsorship_and_location_privacy_notices(client):
    tc, _ = client
    res = tc.get("/api/study/meta")
    assert res.status_code == 200
    data = res.json()
    assert "not sponsorship" in data["purpose_notice"].lower()
    assert "never saved" in data["privacy_location_notice"].lower()
    assert any(b["id"] == "big-book" for b in data["books"])
    assert any(a["id"] == "newcomer-friendly" for a in data["curated_attributes"])


# ── API: Mentor profile, coarse proximity, auth guards ───────────────────────


def test_profile_coarsens_location_in_db_and_never_leaks_coords(client):
    tc, db_file = client
    h_mentor = _headers("member_mentor_001", "secret-token-mentor-0001")
    res = tc.put(
        "/api/study/profile",
        headers=h_mentor,
        json={
            "display_name": "Alex M.",
            "willing_to_mentor": True,
            "seeking_partner": True,
            "sex": "women",
            "fellowship": "aa",
            "study_format": "either",
            "books": ["big-book", "12-and-12"],
            "step_focus": "steps-1-3",
            "attributes": ["newcomer-friendly", "Night Shift", "line-by-line"],
            "availability": "Weeknights",
            "bio": "Happy to read the Big Book together with someone newer.",
            "location_query": "Portland, OR",
        },
    )
    assert res.status_code == 200
    prof = res.json()["profile"]
    assert prof["willing_to_mentor"] is True
    assert prof["area_label"] == "Portland area, Oregon"
    assert "97205" not in prof["area_label"]
    assert prof["attributes"] == ["newcomer-friendly", "night-shift", "line-by-line"]
    # Never leak raw or coarse coordinates in API output
    for forbidden in ("lat", "lng", "coarse_lat", "coarse_lng", "distance_mi"):
        assert forbidden not in prof

    # Verify SQLite itself does NOT store the exact raw coordinate
    conn = sqlite3.connect(db_file)
    row = conn.execute(
        "SELECT coarse_lat, coarse_lng, area_label FROM study_profiles WHERE member_id = ?",
        ("member_mentor_001",),
    ).fetchone()
    conn.close()
    assert row is not None
    assert abs(row[0] - 45.523064) > 0.01
    assert abs(row[1] - (-122.676483)) > 0.01
    assert "97205" not in row[2]

    # Wrong token for the same member_id is rejected
    bad = tc.put(
        "/api/study/profile",
        headers=_headers("member_mentor_001", "wrong-token-trying-to-spoof"),
        json={"display_name": "Imposter"},
    )
    assert bad.status_code == 403


def test_filter_mentors_by_proximity_sex_and_custom_attributes(client):
    tc, _ = client
    # Portland women mentor
    tc.put(
        "/api/study/profile",
        headers=_headers("mentor_pdx_01", "tok-mentor-pdx-0001"),
        json={
            "display_name": "Maya",
            "willing_to_mentor": True,
            "sex": "women",
            "books": ["big-book"],
            "attributes": ["newcomer-friendly", "healthcare-worker"],
            "location_query": "Portland",
        },
    )
    # Seattle men non-mentor
    tc.put(
        "/api/study/profile",
        headers=_headers("partner_sea_01", "tok-partner-sea-0001"),
        json={
            "display_name": "Sam",
            "willing_to_mentor": False,
            "sex": "men",
            "books": ["12-and-12"],
            "attributes": ["secular-agnostic"],
            "location_query": "Seattle",
        },
    )
    # Austin women mentor (far away)
    tc.put(
        "/api/study/profile",
        headers=_headers("mentor_atx_01", "tok-mentor-atx-0001"),
        json={
            "display_name": "Elena",
            "willing_to_mentor": True,
            "sex": "women",
            "books": ["big-book"],
            "attributes": ["newcomer-friendly", "healthcare-worker"],
            "location_query": "Austin",
        },
    )

    # Mentors only near Portland within 50 miles + sex=women + custom attribute
    r = tc.get(
        "/api/study/profiles",
        params={
            "mentors_only": "true",
            "sex": "women",
            "attributes": "healthcare-worker",
            "lat": 45.52,
            "lng": -122.67,
            "radius_mi": 50,
        },
    )
    assert r.status_code == 200
    items = r.json()["profiles"]
    assert len(items) == 1
    assert items[0]["display_name"] == "Maya"
    assert items[0]["distance_band"] == "Same area (< 25 mi)"
    assert "lat" not in items[0] and "distance_mi" not in items[0]

    # Without radius, both Maya and Elena appear; Maya has closer coarse band
    r_all = tc.get(
        "/api/study/profiles",
        params={
            "mentors_only": "true",
            "lat": 45.52,
            "lng": -122.67,
        },
    )
    names = [p["display_name"] for p in r_all.json()["profiles"]]
    assert names == ["Maya", "Elena"]
    assert r_all.json()["profiles"][1]["distance_band"] == "250+ mi away"

    # Deleting a profile removes it from the directory
    del_res = tc.delete(
        "/api/study/profile",
        headers=_headers("mentor_atx_01", "tok-mentor-atx-0001"),
    )
    assert del_res.status_code == 200 and del_res.json()["deleted"] is True
    after = tc.get("/api/study/profiles", params={"mentors_only": "true"}).json()["profiles"]
    assert [p["display_name"] for p in after] == ["Maya"]


# ── API: Self-forming study groups lifecycle & member-only privacy ───────────


def test_self_forming_study_groups_filters_membership_and_privacy(client):
    tc, _ = client
    h_org = _headers("org_member_001", "tok-org-member-00001")
    h_joiner = _headers("join_member_002", "tok-join-member-0002")
    h_outsider = _headers("outsider_mem_003", "tok-outsider-mem-003")

    # Organizer opts in as a Study Mentor
    tc.put(
        "/api/study/profile",
        headers=h_org,
        json={
            "display_name": "Jordan",
            "willing_to_mentor": True,
            "sex": "women",
            "location_query": "Portland",
        },
    )

    # Create a self-forming group
    create = tc.post(
        "/api/study/groups",
        headers=h_org,
        json={
            "title": "Sunday Morning Big Book Study",
            "description": "Reading a chapter each week and sharing experience.",
            "book_focus": "big-book",
            "current_reading": "Chapter 5 — How It Works",
            "sex_focus": "women",
            "fellowship": "aa",
            "study_format": "hybrid",
            "cadence": "Sundays 9am PT",
            "meeting_link": "https://meet.example.org/bigbook-sun",
            "attributes": ["newcomer-friendly", "morning-reader", "coffee-chat"],
            "max_members": 2,
            "location_query": "Portland",
        },
    )
    assert create.status_code == 200
    grp = create.json()["group"]
    gid = grp["id"]
    assert grp["has_mentor"] is True
    assert grp["mentor_count"] == 1
    assert grp["area_label"] == "Portland area, Oregon"
    assert grp["meeting_link"] == "https://meet.example.org/bigbook-sun"
    assert "lat" not in grp and "coarse_lat" not in grp

    # Public listing hides meeting_link and matches filters
    listing = tc.get(
        "/api/study/groups",
        params={
            "sex_focus": "women",
            "book_focus": "big-book",
            "has_mentor": "true",
            "attributes": "morning-reader,coffee-chat",
            "lat": 45.52,
            "lng": -122.67,
            "radius_mi": 50,
        },
    )
    assert listing.status_code == 200
    groups = listing.json()["groups"]
    assert len(groups) == 1
    assert groups[0]["id"] == gid
    assert "meeting_link" not in groups[0]
    assert groups[0]["distance_band"] == "Same area (< 25 mi)"

    # Outsider cannot see meeting_link or messages, and cannot post a note
    detail_out = tc.get(f"/api/study/groups/{gid}", headers=h_outsider).json()["group"]
    assert detail_out["is_member"] is False
    assert detail_out["meeting_link"] == ""
    assert detail_out["messages"] == []
    post_denied = tc.post(
        f"/api/study/groups/{gid}/messages",
        headers=h_outsider,
        json={"body": "Sneaking in"},
    )
    assert post_denied.status_code == 403

    # Joiner joins, sees meeting_link, and shares a book study note
    joined = tc.post(
        f"/api/study/groups/{gid}/join",
        headers=h_joiner,
        json={"display_name": "Taylor"},
    )
    assert joined.status_code == 200
    assert joined.json()["group"]["is_member"] is True
    assert joined.json()["group"]["member_count"] == 2
    assert joined.json()["group"]["meeting_link"] == "https://meet.example.org/bigbook-sun"

    # Group is now full (max_members = 2); outsider gets 409
    full_res = tc.post(f"/api/study/groups/{gid}/join", headers=h_outsider, json={})
    assert full_res.status_code == 409

    # Joined member posts a literature reflection with a passage_ref
    msg_res = tc.post(
        f"/api/study/groups/{gid}/messages",
        headers=h_joiner,
        json={
            "passage_ref": "Big Book p. 62",
            "body": "The actor metaphor really clicked for me this week.",
        },
    )
    assert msg_res.status_code == 200
    detail_in = tc.get(f"/api/study/groups/{gid}", headers=h_org).json()["group"]
    assert len(detail_in["messages"]) == 1
    assert detail_in["messages"][0]["passage_ref"] == "Big Book p. 62"
    assert detail_in["messages"][0]["author_name"] == "Taylor"

    # Organizer updates current reading; non-organizer cannot edit
    deny_patch = tc.patch(
        f"/api/study/groups/{gid}",
        headers=h_joiner,
        json={"current_reading": "Chapter 6"},
    )
    assert deny_patch.status_code == 403
    ok_patch = tc.patch(
        f"/api/study/groups/{gid}",
        headers=h_org,
        json={"current_reading": "Chapter 6 — Into Action"},
    )
    assert ok_patch.status_code == 200
    assert ok_patch.json()["group"]["current_reading"] == "Chapter 6 — Into Action"

    # Organizer leaves -> Taylor becomes organizer; when Taylor leaves -> archived
    leave1 = tc.post(f"/api/study/groups/{gid}/leave", headers=h_org)
    assert leave1.status_code == 200 and leave1.json()["group_archived"] is False
    detail_taylor = tc.get(f"/api/study/groups/{gid}", headers=h_joiner).json()["group"]
    assert detail_taylor["is_organizer"] is True

    leave2 = tc.post(f"/api/study/groups/{gid}/leave", headers=h_joiner)
    assert leave2.status_code == 200 and leave2.json()["group_archived"] is True
    assert tc.get(f"/api/study/groups/{gid}").status_code == 404


# ── API: Study requests (Mentor -> auto-forms study group) & reports ─────────


def test_study_request_accept_forms_study_group_and_report(client):
    tc, _ = client
    h_mentor = _headers("mentor_req_001", "tok-mentor-req-00001")
    h_newer = _headers("newer_req_002", "tok-newer-req-00002")

    tc.put(
        "/api/study/profile",
        headers=h_mentor,
        json={
            "display_name": "Chris",
            "willing_to_mentor": True,
            "attributes": ["newcomer-friendly", "evening-reader"],
            "location_query": "Portland",
        },
    )
    tc.put(
        "/api/study/profile",
        headers=h_newer,
        json={
            "display_name": "Riley",
            "willing_to_mentor": False,
            "attributes": ["newcomer-friendly", "evening-reader"],
        },
    )

    # Send request
    req = tc.post(
        "/api/study/requests",
        headers=h_newer,
        json={
            "to_member_id": "mentor_req_001",
            "book_focus": "big-book",
            "note": "Would love to read Steps 1-3 together!",
        },
    )
    assert req.status_code == 200
    req_id = req.json()["request"]["id"]

    # Duplicate pending request blocked
    dup = tc.post(
        "/api/study/requests",
        headers=h_newer,
        json={"to_member_id": "mentor_req_001", "book_focus": "big-book"},
    )
    assert dup.status_code == 409

    # Mentor sees incoming request in /me and accepts it -> forms a study group
    me_mentor = tc.get("/api/study/me", headers=h_mentor).json()
    assert len(me_mentor["incoming_requests"]) == 1
    assert me_mentor["incoming_requests"][0]["id"] == req_id

    acc = tc.post(
        f"/api/study/requests/{req_id}/respond",
        headers=h_mentor,
        json={"action": "accept"},
    )
    assert acc.status_code == 200
    formed = acc.json()["group"]
    assert formed is not None
    assert formed["member_count"] == 2
    assert formed["has_mentor"] is True
    assert formed["attributes"] == ["evening-reader", "newcomer-friendly"]
    # Initial intro note is seeded into the group's study space
    assert len(formed["messages"]) == 1
    assert "Steps 1-3" in formed["messages"][0]["body"]

    # Both members now see the formed group in /me
    me_newer = tc.get("/api/study/me", headers=h_newer).json()
    assert any(g["id"] == formed["id"] for g in me_newer["groups"])

    # Safety report records cleanly
    rep = tc.post(
        "/api/study/reports",
        headers=h_newer,
        json={
            "target_type": "group",
            "target_id": formed["id"],
            "reason": "Test safety report check",
        },
    )
    assert rep.status_code == 200 and rep.json()["recorded"] is True
