"""SQLite-backed 12-step peer study mentors & self-forming study groups store.

Purpose:
  - Let members opt in to indicate they are willing to study the 12 steps and
    recovery literature with someone newer as a **study mentor** (peer book
    study, explicitly NOT sponsorship).
  - Let members discover compatible study partners/mentors and self-form book
    study groups using filters including coarse proximity, sex/group focus,
    literature focus, fellowship, format, and self-described attributes.

Privacy guarantees:
  - Anonymous per-install identity (`member_id` + high-entropy `member_token`
    stored only as SHA-256 hash). No email, phone number, or real name needed.
  - Exact coordinates are NEVER stored or returned. Any incoming lat/lng is
    immediately snapped to a coarse ~0.25° grid cell center (~15–20 miles),
    ZIP/postal codes and street numbers are stripped from `area_label`, and
    distance is only ever exposed as broad bands (`Same area (< 25 mi)`,
    `Within 50 mi`, `Within 100 mi`, `Within 250 mi`, `250+ mi away`).
  - Study group `meeting_link` and discussion messages are only returned to
    authenticated members of that group.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import math
import os
import re
import sqlite3
import time
from typing import Any
from uuid import uuid4

DEFAULT_DB_PATH = os.environ.get("STUDY_GROUPS_DB_PATH", "study_groups.db")

EARTH_RADIUS_MI = 3958.8
# ~0.25 degrees ≈ 17.25 miles N-S and ~12-17 miles E-W in mid-latitudes.
COARSEN_GRID_DEG = 0.25

NON_SPONSORSHIP_NOTICE = (
    "Peer 12-step book study — not sponsorship. This space is for reading the "
    "literature together, studying the 12 steps, and sharing experience with "
    "study partners and study mentors. For a sponsor, connect with members at "
    "your fellowship meetings."
)

STUDY_BOOKS: list[dict[str, str]] = [
    {"id": "big-book", "label": "Alcoholics Anonymous (Big Book)"},
    {"id": "12-and-12", "label": "Twelve Steps and Twelve Traditions"},
    {"id": "living-sober", "label": "Living Sober"},
    {"id": "as-bill-sees-it", "label": "As Bill Sees It"},
    {"id": "daily-reflections", "label": "Daily Reflections"},
    {"id": "na-basic-text", "label": "NA Basic Text"},
    {"id": "step-working-guide", "label": "Step Working Guide"},
    {"id": "other", "label": "Other recovery literature"},
]
VALID_BOOK_IDS = {b["id"] for b in STUDY_BOOKS}

STEP_FOCUS_OPTIONS: list[dict[str, str]] = [
    {"id": "any", "label": "Any / All 12 Steps"},
    {"id": "steps-1-3", "label": "Steps 1–3"},
    {"id": "steps-4-5", "label": "Steps 4–5"},
    {"id": "steps-6-9", "label": "Steps 6–9"},
    {"id": "steps-10-12", "label": "Steps 10–12"},
    {"id": "book-study", "label": "Chapter-by-chapter book study"},
    {"id": "traditions", "label": "Twelve Traditions"},
]
VALID_STEP_FOCUS_IDS = {s["id"] for s in STEP_FOCUS_OPTIONS}

PROFILE_SEX_OPTIONS: list[dict[str, str]] = [
    {"id": "unspecified", "label": "Prefer not to say"},
    {"id": "women", "label": "Women"},
    {"id": "men", "label": "Men"},
    {"id": "non_binary", "label": "Non-binary"},
]
VALID_PROFILE_SEX = {s["id"] for s in PROFILE_SEX_OPTIONS}

GROUP_SEX_FOCUS_OPTIONS: list[dict[str, str]] = [
    {"id": "all", "label": "Open to all"},
    {"id": "women", "label": "Women's study"},
    {"id": "men", "label": "Men's study"},
    {"id": "non_binary", "label": "Non-binary / Gender-inclusive"},
]
VALID_GROUP_SEX_FOCUS = {s["id"] for s in GROUP_SEX_FOCUS_OPTIONS}

PROFILE_FORMAT_OPTIONS: list[dict[str, str]] = [
    {"id": "either", "label": "Online or in-person"},
    {"id": "online", "label": "Online only"},
    {"id": "in_person", "label": "In-person"},
]
VALID_PROFILE_FORMATS = {f["id"] for f in PROFILE_FORMAT_OPTIONS}

GROUP_FORMAT_OPTIONS: list[dict[str, str]] = [
    {"id": "online", "label": "Online"},
    {"id": "in_person", "label": "In-person"},
    {"id": "hybrid", "label": "Hybrid"},
]
VALID_GROUP_FORMATS = {f["id"] for f in GROUP_FORMAT_OPTIONS}

FELLOWSHIP_OPTIONS: list[dict[str, str]] = [
    {"id": "any", "label": "Any 12-Step"},
    {"id": "aa", "label": "A.A."},
    {"id": "na", "label": "N.A."},
    {"id": "al_anon", "label": "Al-Anon"},
    {"id": "ca", "label": "C.A."},
    {"id": "cma", "label": "C.M.A."},
    {"id": "other", "label": "Other fellowship"},
]
VALID_FELLOWSHIPS = {f["id"] for f in FELLOWSHIP_OPTIONS}

CURATED_ATTRIBUTES: list[dict[str, str]] = [
    {"id": "newcomer-friendly", "label": "Newcomer-friendly"},
    {"id": "line-by-line", "label": "Line-by-line reading"},
    {"id": "young-people", "label": "Young people"},
    {"id": "lgbtq+", "label": "LGBTQ+"},
    {"id": "secular-agnostic", "label": "Secular / Agnostic"},
    {"id": "parents", "label": "Parents"},
    {"id": "veterans", "label": "Veterans"},
    {"id": "professionals", "label": "Professionals"},
    {"id": "morning-reader", "label": "Morning reader"},
    {"id": "evening-reader", "label": "Evening reader"},
    {"id": "weekend-study", "label": "Weekend study"},
    {"id": "quiet-paced", "label": "Quiet & unhurried"},
    {"id": "long-term-recovery", "label": "Long-term recovery"},
    {"id": "returning-to-steps", "label": "Returning to the steps"},
    {"id": "spanish-speaking", "label": "Spanish-speaking"},
]

RADIUS_OPTIONS_MI = [25, 50, 100, 250]

_MEMBER_ID_RE = re.compile(r"^[A-Za-z0-9_-]{8,80}$")
_POSTAL_RE = re.compile(
    r"\b(?:\d{5}(?:-\d{4})?|[A-Z]\d[A-Z]\s?\d[A-Z]\d|[A-Z]{1,2}\d[A-Z\d]?\s?\d[A-Z]{2})\b",
    re.IGNORECASE,
)
_STREET_NUM_RE = re.compile(r"^\s*\d+[A-Za-z]?\s+")
_ATTR_CLEAN_RE = re.compile(r"[^a-z0-9+-]+")


class StudyError(Exception):
    """Domain error with an HTTP status code."""

    def __init__(self, message: str, status_code: int = 400) -> None:
        super().__init__(message)
        self.message = message
        self.status_code = status_code


def get_meta() -> dict[str, Any]:
    return {
        "purpose_notice": NON_SPONSORSHIP_NOTICE,
        "privacy_location_notice": (
            "Your exact location is never saved or shown. Areas are snapped to "
            "a rough ~15–20 mile regional grid and shared only as broad "
            "distance ranges."
        ),
        "books": STUDY_BOOKS,
        "step_focus_options": STEP_FOCUS_OPTIONS,
        "profile_sex_options": PROFILE_SEX_OPTIONS,
        "group_sex_focus_options": GROUP_SEX_FOCUS_OPTIONS,
        "profile_format_options": PROFILE_FORMAT_OPTIONS,
        "group_format_options": GROUP_FORMAT_OPTIONS,
        "fellowship_options": FELLOWSHIP_OPTIONS,
        "curated_attributes": CURATED_ATTRIBUTES,
        "radius_options_mi": RADIUS_OPTIONS_MI,
    }


def _hash_token(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def _validate_member_id(member_id: str) -> str:
    cleaned = (member_id or "").strip()
    if not _MEMBER_ID_RE.fullmatch(cleaned):
        raise StudyError("Invalid member id.", 400)
    return cleaned


def _validate_token(token: str) -> str:
    cleaned = (token or "").strip()
    if len(cleaned) < 16 or len(cleaned) > 128:
        raise StudyError("Missing or invalid study session token.", 401)
    return cleaned


def coarsen_coordinates(
    lat: float | None, lng: float | None
) -> tuple[float | None, float | None]:
    """Snap coordinates to the center of a coarse 0.25° grid cell.

    Never preserves fine GPS location. Returns (None, None) if either coordinate
    is missing or invalid.
    """
    if lat is None or lng is None:
        return None, None
    try:
        flat = float(lat)
        flng = float(lng)
    except (TypeError, ValueError):
        return None, None
    if (
        math.isnan(flat)
        or math.isnan(flng)
        or not (-90.0 <= flat <= 90.0 and -180.0 <= flng <= 180.0)
        or (flat == 0.0 and flng == 0.0)
    ):
        return None, None

    cell_lat = (math.floor(flat / COARSEN_GRID_DEG) + 0.5) * COARSEN_GRID_DEG
    cell_lng = (math.floor(flng / COARSEN_GRID_DEG) + 0.5) * COARSEN_GRID_DEG
    cell_lat = max(-89.875, min(89.875, round(cell_lat, 4)))
    cell_lng = max(-179.875, min(179.875, round(cell_lng, 4)))
    return cell_lat, cell_lng


def sanitize_area_label(raw: str | None) -> str:
    """Turn a raw geocoded label into a coarse city/region label without ZIPs
    or street addresses.

    Example: "97205, Portland, Oregon" -> "Portland area, Oregon"
             "123 Main St, Austin, TX 78701" -> "Austin area, TX"
    """
    if not raw:
        return ""
    cleaned = _POSTAL_RE.sub("", raw).strip()
    raw_parts = [p.strip() for p in cleaned.split(",") if p.strip()]
    parts: list[str] = []
    for part in raw_parts:
        # Drop pure numeric or street-address-like segments.
        if re.fullmatch(r"[\d\s\-]+", part):
            continue
        if _STREET_NUM_RE.match(part):
            continue
        parts.append(part)
    if not parts:
        return ""
    # Prefer city + state/region (drop trailing country if we already have 2+ parts)
    if len(parts) >= 3:
        parts = parts[:2]
    first = parts[0]
    if not first.lower().endswith(" area") and not first.lower().endswith(" metro"):
        first = f"{first} area"
    out = ", ".join([first, *parts[1:]])
    return out[:80].strip()


def haversine_mi(lat1: float, lng1: float, lat2: float, lng2: float) -> float:
    dlat = math.radians(lat2 - lat1)
    dlng = math.radians(lng2 - lng1)
    a = (
        math.sin(dlat / 2) ** 2
        + math.cos(math.radians(lat1))
        * math.cos(math.radians(lat2))
        * math.sin(dlng / 2) ** 2
    )
    return 2.0 * EARTH_RADIUS_MI * math.asin(min(1.0, math.sqrt(a)))


def distance_band_and_rank(miles: float | None) -> tuple[str | None, int]:
    """Return a privacy-preserving broad distance band and bucket rank."""
    if miles is None:
        return None, 99
    if miles <= 25.0:
        return "Same area (< 25 mi)", 0
    if miles <= 50.0:
        return "Within 50 mi", 1
    if miles <= 100.0:
        return "Within 100 mi", 2
    if miles <= 250.0:
        return "Within 250 mi", 3
    return "250+ mi away", 4


def normalize_attributes(raw: list[str] | str | None, max_items: int = 10) -> list[str]:
    """Normalize self-described attribute tags into clean lowercase slugs."""
    if raw is None:
        return []
    if isinstance(raw, str):
        items = [x for x in raw.split(",")]
    else:
        items = list(raw)
    out: list[str] = []
    seen: set[str] = set()
    for item in items:
        s = str(item or "").strip().lower()
        s = s.replace("_", "-").replace("/", "-")
        s = _ATTR_CLEAN_RE.sub("-", s)
        s = re.sub(r"-{2,}", "-", s).strip("-")
        if not s:
            continue
        s = s[:32].rstrip("-")
        if s and s not in seen:
            seen.add(s)
            out.append(s)
        if len(out) >= max_items:
            break
    return out


def normalize_books(raw: list[str] | None) -> list[str]:
    if not raw:
        return ["big-book"]
    out: list[str] = []
    seen: set[str] = set()
    for b in raw:
        bid = str(b or "").strip().lower()
        if bid in VALID_BOOK_IDS and bid not in seen:
            seen.add(bid)
            out.append(bid)
    return out or ["big-book"]


def _clean_text(value: str | None, max_len: int) -> str:
    text = re.sub(r"\s+", " ", (value or "").strip())
    return text[:max_len]


def _clean_multiline(value: str | None, max_len: int) -> str:
    text = (value or "").strip()
    text = re.sub(r"\r\n?", "\n", text)
    text = re.sub(r"\n{3,}", "\n\n", text)
    return text[:max_len]


def _validate_meeting_link(value: str | None) -> str:
    link = (value or "").strip()[:300]
    if not link:
        return ""
    if not (link.startswith("https://") or link.startswith("http://")):
        raise StudyError("Meeting link must start with https:// or http://.", 400)
    return link


class StudyGroupStore:
    """SQLite persistence & query engine for Step Study mentors and groups."""

    def __init__(self, db_path: str | None = None) -> None:
        self.db_path = db_path or os.environ.get("STUDY_GROUPS_DB_PATH", DEFAULT_DB_PATH)
        parent = os.path.dirname(os.path.abspath(self.db_path))
        if parent and not os.path.isdir(parent):
            os.makedirs(parent, exist_ok=True)
        self._init_db()

    def _conn(self) -> sqlite3.Connection:
        conn = sqlite3.connect(self.db_path)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA foreign_keys = ON")
        return conn

    def _init_db(self) -> None:
        with self._conn() as conn:
            conn.execute("PRAGMA journal_mode = WAL")
            conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS study_identities (
                    member_id TEXT PRIMARY KEY,
                    token_hash TEXT NOT NULL,
                    created_at REAL NOT NULL
                );

                CREATE TABLE IF NOT EXISTS study_profiles (
                    member_id TEXT PRIMARY KEY,
                    display_name TEXT NOT NULL,
                    willing_to_mentor INTEGER NOT NULL DEFAULT 0,
                    seeking_partner INTEGER NOT NULL DEFAULT 1,
                    is_listed INTEGER NOT NULL DEFAULT 1,
                    sex TEXT NOT NULL DEFAULT 'unspecified',
                    fellowship TEXT NOT NULL DEFAULT 'any',
                    study_format TEXT NOT NULL DEFAULT 'either',
                    books_json TEXT NOT NULL DEFAULT '["big-book"]',
                    step_focus TEXT NOT NULL DEFAULT 'any',
                    attributes_json TEXT NOT NULL DEFAULT '[]',
                    availability TEXT NOT NULL DEFAULT '',
                    bio TEXT NOT NULL DEFAULT '',
                    area_label TEXT NOT NULL DEFAULT '',
                    coarse_lat REAL,
                    coarse_lng REAL,
                    updated_at REAL NOT NULL
                );

                CREATE TABLE IF NOT EXISTS study_groups (
                    id TEXT PRIMARY KEY,
                    creator_id TEXT NOT NULL,
                    title TEXT NOT NULL,
                    description TEXT NOT NULL DEFAULT '',
                    book_focus TEXT NOT NULL DEFAULT 'big-book',
                    current_reading TEXT NOT NULL DEFAULT '',
                    sex_focus TEXT NOT NULL DEFAULT 'all',
                    fellowship TEXT NOT NULL DEFAULT 'any',
                    study_format TEXT NOT NULL DEFAULT 'online',
                    cadence TEXT NOT NULL DEFAULT '',
                    meeting_link TEXT NOT NULL DEFAULT '',
                    attributes_json TEXT NOT NULL DEFAULT '[]',
                    max_members INTEGER NOT NULL DEFAULT 6,
                    is_open INTEGER NOT NULL DEFAULT 1,
                    area_label TEXT NOT NULL DEFAULT '',
                    coarse_lat REAL,
                    coarse_lng REAL,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL
                );

                CREATE TABLE IF NOT EXISTS study_group_members (
                    group_id TEXT NOT NULL,
                    member_id TEXT NOT NULL,
                    role TEXT NOT NULL DEFAULT 'member',
                    joined_at REAL NOT NULL,
                    PRIMARY KEY (group_id, member_id),
                    FOREIGN KEY (group_id) REFERENCES study_groups(id) ON DELETE CASCADE
                );

                CREATE TABLE IF NOT EXISTS study_group_messages (
                    id TEXT PRIMARY KEY,
                    group_id TEXT NOT NULL,
                    member_id TEXT NOT NULL,
                    author_name TEXT NOT NULL,
                    passage_ref TEXT NOT NULL DEFAULT '',
                    body TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    FOREIGN KEY (group_id) REFERENCES study_groups(id) ON DELETE CASCADE
                );

                CREATE TABLE IF NOT EXISTS study_requests (
                    id TEXT PRIMARY KEY,
                    from_member_id TEXT NOT NULL,
                    to_member_id TEXT NOT NULL,
                    book_focus TEXT NOT NULL DEFAULT 'big-book',
                    note TEXT NOT NULL DEFAULT '',
                    status TEXT NOT NULL DEFAULT 'pending',
                    formed_group_id TEXT,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL
                );

                CREATE TABLE IF NOT EXISTS study_reports (
                    id TEXT PRIMARY KEY,
                    reporter_id TEXT NOT NULL,
                    target_type TEXT NOT NULL,
                    target_id TEXT NOT NULL,
                    reason TEXT NOT NULL,
                    created_at REAL NOT NULL
                );

                CREATE INDEX IF NOT EXISTS idx_study_profiles_listed
                    ON study_profiles (is_listed, willing_to_mentor, updated_at DESC);
                CREATE INDEX IF NOT EXISTS idx_study_groups_updated
                    ON study_groups (is_open, updated_at DESC);
                CREATE INDEX IF NOT EXISTS idx_study_messages_group
                    ON study_group_messages (group_id, created_at ASC);
                CREATE INDEX IF NOT EXISTS idx_study_requests_to
                    ON study_requests (to_member_id, status, updated_at DESC);
                CREATE INDEX IF NOT EXISTS idx_study_requests_from
                    ON study_requests (from_member_id, status, updated_at DESC);
                """
            )

    # ── Anonymous ownership verification ─────────────────────────────────────

    def _ensure_identity(
        self, conn: sqlite3.Connection, member_id: str, token: str
    ) -> str:
        mid = _validate_member_id(member_id)
        tok = _validate_token(token)
        tok_hash = _hash_token(tok)
        row = conn.execute(
            "SELECT token_hash FROM study_identities WHERE member_id = ?", (mid,)
        ).fetchone()
        if row is None:
            conn.execute(
                "INSERT INTO study_identities (member_id, token_hash, created_at) "
                "VALUES (?, ?, ?)",
                (mid, tok_hash, time.time()),
            )
            return mid
        if not hmac.compare_digest(row["token_hash"], tok_hash):
            raise StudyError("Invalid study session token for this member.", 403)
        return mid

    def verify_optional_identity(
        self, member_id: str | None, token: str | None
    ) -> str | None:
        if not member_id or not token:
            return None
        try:
            mid = _validate_member_id(member_id)
            tok = _validate_token(token)
        except StudyError:
            return None
        with self._conn() as conn:
            row = conn.execute(
                "SELECT token_hash FROM study_identities WHERE member_id = ?", (mid,)
            ).fetchone()
            if row is None:
                return None
            if not hmac.compare_digest(row["token_hash"], _hash_token(tok)):
                return None
            return mid

    # ── Serializers (NEVER include raw/coarse coordinates) ───────────────────

    def _serialize_profile(
        self,
        row: sqlite3.Row,
        *,
        origin: tuple[float | None, float | None] = (None, None),
        include_private_flags: bool = False,
    ) -> tuple[dict[str, Any], int]:
        band: str | None = None
        rank = 99
        o_lat, o_lng = origin
        if (
            o_lat is not None
            and o_lng is not None
            and row["coarse_lat"] is not None
            and row["coarse_lng"] is not None
        ):
            miles = haversine_mi(o_lat, o_lng, row["coarse_lat"], row["coarse_lng"])
            band, rank = distance_band_and_rank(miles)

        payload: dict[str, Any] = {
            "member_id": row["member_id"],
            "display_name": row["display_name"],
            "willing_to_mentor": bool(row["willing_to_mentor"]),
            "seeking_partner": bool(row["seeking_partner"]),
            "sex": row["sex"],
            "fellowship": row["fellowship"],
            "study_format": row["study_format"],
            "books": json.loads(row["books_json"] or "[]"),
            "step_focus": row["step_focus"],
            "attributes": json.loads(row["attributes_json"] or "[]"),
            "availability": row["availability"] or "",
            "bio": row["bio"] or "",
            "area_label": row["area_label"] or "",
            "has_area": row["coarse_lat"] is not None and row["coarse_lng"] is not None,
            "distance_band": band,
            "updated_at": row["updated_at"],
        }
        if include_private_flags:
            payload["is_listed"] = bool(row["is_listed"])
        return payload, rank

    def _serialize_group(
        self,
        conn: sqlite3.Connection,
        row: sqlite3.Row,
        *,
        requester_id: str | None = None,
        origin: tuple[float | None, float | None] = (None, None),
        include_member_secrets: bool = False,
    ) -> tuple[dict[str, Any], int]:
        member_rows = conn.execute(
            """
            SELECT m.member_id, m.role, m.joined_at,
                   COALESCE(p.display_name, 'Study member') AS display_name,
                   COALESCE(p.willing_to_mentor, 0) AS willing_to_mentor,
                   COALESCE(p.attributes_json, '[]') AS attributes_json,
                   COALESCE(p.area_label, '') AS area_label
            FROM study_group_members m
            LEFT JOIN study_profiles p ON p.member_id = m.member_id
            WHERE m.group_id = ?
            ORDER BY CASE m.role WHEN 'organizer' THEN 0 ELSE 1 END, m.joined_at ASC
            """,
            (row["id"],),
        ).fetchall()

        member_count = len(member_rows)
        mentor_count = sum(1 for mr in member_rows if mr["willing_to_mentor"])
        is_member = bool(
            requester_id and any(mr["member_id"] == requester_id for mr in member_rows)
        )
        is_organizer = bool(
            requester_id
            and any(
                mr["member_id"] == requester_id and mr["role"] == "organizer"
                for mr in member_rows
            )
        )

        band: str | None = None
        rank = 99
        o_lat, o_lng = origin
        if (
            o_lat is not None
            and o_lng is not None
            and row["coarse_lat"] is not None
            and row["coarse_lng"] is not None
        ):
            miles = haversine_mi(o_lat, o_lng, row["coarse_lat"], row["coarse_lng"])
            band, rank = distance_band_and_rank(miles)

        payload: dict[str, Any] = {
            "id": row["id"],
            "title": row["title"],
            "description": row["description"] or "",
            "book_focus": row["book_focus"],
            "current_reading": row["current_reading"] or "",
            "sex_focus": row["sex_focus"],
            "fellowship": row["fellowship"],
            "study_format": row["study_format"],
            "cadence": row["cadence"] or "",
            "attributes": json.loads(row["attributes_json"] or "[]"),
            "max_members": int(row["max_members"]),
            "member_count": member_count,
            "spots_left": max(0, int(row["max_members"]) - member_count),
            "mentor_count": mentor_count,
            "has_mentor": mentor_count > 0,
            "is_open": bool(row["is_open"]) and member_count < int(row["max_members"]),
            "accepting_members": bool(row["is_open"]),
            "area_label": row["area_label"] or "",
            "has_area": row["coarse_lat"] is not None and row["coarse_lng"] is not None,
            "distance_band": band,
            "is_member": is_member,
            "is_organizer": is_organizer,
            "created_at": row["created_at"],
            "updated_at": row["updated_at"],
        }

        if include_member_secrets:
            payload["members"] = [
                {
                    "member_id": mr["member_id"],
                    "display_name": mr["display_name"],
                    "role": mr["role"],
                    "willing_to_mentor": bool(mr["willing_to_mentor"]),
                    "attributes": json.loads(mr["attributes_json"] or "[]"),
                    "area_label": mr["area_label"] or "",
                    "joined_at": mr["joined_at"],
                }
                for mr in member_rows
            ]
            if is_member:
                payload["meeting_link"] = row["meeting_link"] or ""
                msg_rows = conn.execute(
                    """
                    SELECT id, group_id, member_id, author_name, passage_ref, body, created_at
                    FROM study_group_messages
                    WHERE group_id = ?
                    ORDER BY created_at ASC
                    LIMIT 200
                    """,
                    (row["id"],),
                ).fetchall()
                payload["messages"] = [
                    {
                        "id": m["id"],
                        "group_id": m["group_id"],
                        "member_id": m["member_id"],
                        "author_name": m["author_name"],
                        "passage_ref": m["passage_ref"] or "",
                        "body": m["body"],
                        "created_at": m["created_at"],
                    }
                    for m in msg_rows
                ]
            else:
                payload["meeting_link"] = ""
                payload["messages"] = []
        return payload, rank

    # ── Profile operations ───────────────────────────────────────────────────

    def upsert_profile(
        self,
        member_id: str,
        token: str,
        *,
        display_name: str,
        willing_to_mentor: bool = False,
        seeking_partner: bool = True,
        is_listed: bool = True,
        sex: str = "unspecified",
        fellowship: str = "any",
        study_format: str = "either",
        books: list[str] | None = None,
        step_focus: str = "any",
        attributes: list[str] | None = None,
        availability: str = "",
        bio: str = "",
        area_label: str = "",
        lat: float | None = None,
        lng: float | None = None,
        clear_area: bool = False,
    ) -> dict[str, Any]:
        clean_name = _clean_text(display_name, 40)
        if len(clean_name) < 2:
            raise StudyError("Display name must be at least 2 characters.", 400)

        sex_val = (sex or "unspecified").strip().lower()
        if sex_val not in VALID_PROFILE_SEX:
            raise StudyError(f"Unsupported sex value: {sex_val}", 400)

        fellowship_val = (fellowship or "any").strip().lower()
        if fellowship_val not in VALID_FELLOWSHIPS:
            raise StudyError(f"Unsupported fellowship: {fellowship_val}", 400)

        fmt_val = (study_format or "either").strip().lower()
        if fmt_val not in VALID_PROFILE_FORMATS:
            raise StudyError(f"Unsupported study format: {fmt_val}", 400)

        step_val = (step_focus or "any").strip().lower()
        if step_val not in VALID_STEP_FOCUS_IDS:
            raise StudyError(f"Unsupported step focus: {step_val}", 400)

        books_list = normalize_books(books)
        attrs_list = normalize_attributes(attributes)
        avail_clean = _clean_text(availability, 120)
        bio_clean = _clean_multiline(bio, 500)

        with self._conn() as conn:
            mid = self._ensure_identity(conn, member_id, token)
            existing = conn.execute(
                "SELECT area_label, coarse_lat, coarse_lng FROM study_profiles WHERE member_id = ?",
                (mid,),
            ).fetchone()

            if clear_area:
                coarse_lat, coarse_lng, clean_area = None, None, ""
            elif lat is not None and lng is not None:
                coarse_lat, coarse_lng = coarsen_coordinates(lat, lng)
                clean_area = sanitize_area_label(area_label)
            elif area_label and existing is not None:
                coarse_lat = existing["coarse_lat"]
                coarse_lng = existing["coarse_lng"]
                clean_area = sanitize_area_label(area_label)
            elif existing is not None:
                coarse_lat = existing["coarse_lat"]
                coarse_lng = existing["coarse_lng"]
                clean_area = existing["area_label"]
            else:
                coarse_lat, coarse_lng = None, None
                clean_area = sanitize_area_label(area_label)

            now = time.time()
            conn.execute(
                """
                INSERT INTO study_profiles (
                    member_id, display_name, willing_to_mentor, seeking_partner,
                    is_listed, sex, fellowship, study_format, books_json,
                    step_focus, attributes_json, availability, bio,
                    area_label, coarse_lat, coarse_lng, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(member_id) DO UPDATE SET
                    display_name = excluded.display_name,
                    willing_to_mentor = excluded.willing_to_mentor,
                    seeking_partner = excluded.seeking_partner,
                    is_listed = excluded.is_listed,
                    sex = excluded.sex,
                    fellowship = excluded.fellowship,
                    study_format = excluded.study_format,
                    books_json = excluded.books_json,
                    step_focus = excluded.step_focus,
                    attributes_json = excluded.attributes_json,
                    availability = excluded.availability,
                    bio = excluded.bio,
                    area_label = excluded.area_label,
                    coarse_lat = excluded.coarse_lat,
                    coarse_lng = excluded.coarse_lng,
                    updated_at = excluded.updated_at
                """,
                (
                    mid,
                    clean_name,
                    1 if willing_to_mentor else 0,
                    1 if seeking_partner else 0,
                    1 if is_listed else 0,
                    sex_val,
                    fellowship_val,
                    fmt_val,
                    json.dumps(books_list),
                    step_val,
                    json.dumps(attrs_list),
                    avail_clean,
                    bio_clean,
                    clean_area,
                    coarse_lat,
                    coarse_lng,
                    now,
                ),
            )
            row = conn.execute(
                "SELECT * FROM study_profiles WHERE member_id = ?", (mid,)
            ).fetchone()
            profile, _ = self._serialize_profile(row, include_private_flags=True)
            return profile

    def delete_profile(self, member_id: str, token: str) -> dict[str, Any]:
        with self._conn() as conn:
            mid = self._ensure_identity(conn, member_id, token)
            deleted = conn.execute(
                "DELETE FROM study_profiles WHERE member_id = ?", (mid,)
            ).rowcount
            conn.execute(
                "UPDATE study_requests SET status = 'cancelled', updated_at = ? "
                "WHERE (from_member_id = ? OR to_member_id = ?) AND status = 'pending'",
                (time.time(), mid, mid),
            )
        return {"deleted": deleted > 0}

    def list_profiles(
        self,
        *,
        mentors_only: bool = False,
        sex: str | None = None,
        fellowship: str | None = None,
        study_format: str | None = None,
        book: str | None = None,
        step_focus: str | None = None,
        attributes: list[str] | None = None,
        q: str | None = None,
        lat: float | None = None,
        lng: float | None = None,
        radius_mi: float | None = None,
        exclude_member_id: str | None = None,
        limit: int = 60,
    ) -> dict[str, Any]:
        origin = coarsen_coordinates(lat, lng)
        req_attrs = set(normalize_attributes(attributes))
        q_lower = (q or "").strip().lower()
        sex_f = (sex or "").strip().lower()
        fel_f = (fellowship or "").strip().lower()
        fmt_f = (study_format or "").strip().lower()
        book_f = (book or "").strip().lower()
        step_f = (step_focus or "").strip().lower()

        with self._conn() as conn:
            rows = conn.execute(
                "SELECT * FROM study_profiles WHERE is_listed = 1 ORDER BY updated_at DESC"
            ).fetchall()

        scored: list[tuple[int, int, float, dict[str, Any]]] = []
        for row in rows:
            if exclude_member_id and row["member_id"] == exclude_member_id:
                continue
            if mentors_only and not row["willing_to_mentor"]:
                continue
            if sex_f and sex_f not in ("all", "any") and row["sex"] != sex_f:
                continue
            if fel_f and fel_f != "any":
                if row["fellowship"] not in (fel_f, "any"):
                    continue
            if fmt_f and fmt_f not in ("all", "any", "either"):
                if row["study_format"] not in (fmt_f, "either"):
                    continue
            books_list = json.loads(row["books_json"] or "[]")
            if book_f and book_f not in ("all", "any") and book_f not in books_list:
                continue
            if step_f and step_f not in ("all", "any"):
                if row["step_focus"] not in (step_f, "any"):
                    continue

            attrs_list = json.loads(row["attributes_json"] or "[]")
            if req_attrs and not req_attrs.issubset(set(attrs_list)):
                continue

            if q_lower:
                haystack = " ".join(
                    [
                        row["display_name"] or "",
                        row["bio"] or "",
                        row["availability"] or "",
                        row["area_label"] or "",
                        " ".join(attrs_list),
                        " ".join(books_list),
                    ]
                ).lower()
                if q_lower not in haystack:
                    continue

            # Proximity filter against coarse cells only
            if origin[0] is not None and origin[1] is not None and radius_mi is not None:
                if row["coarse_lat"] is None or row["coarse_lng"] is None:
                    continue
                dist = haversine_mi(
                    origin[0], origin[1], row["coarse_lat"], row["coarse_lng"]
                )
                if dist > radius_mi:
                    continue

            item, band_rank = self._serialize_profile(row, origin=origin)
            mentor_rank = 0 if item["willing_to_mentor"] else 1
            scored.append((band_rank, mentor_rank, -float(item["updated_at"]), item))

        # Sort by coarse distance band (never exact miles), mentors first, then recent
        scored.sort(key=lambda t: (t[0], t[1], t[2]))
        profiles = [t[3] for t in scored[: max(1, min(limit, 100))]]
        return {
            "profiles": profiles,
            "count": len(profiles),
            "purpose_notice": NON_SPONSORSHIP_NOTICE,
        }

    # ── Study Group operations ───────────────────────────────────────────────

    def create_group(
        self,
        member_id: str,
        token: str,
        *,
        title: str,
        description: str = "",
        book_focus: str = "big-book",
        current_reading: str = "",
        sex_focus: str = "all",
        fellowship: str = "any",
        study_format: str = "online",
        cadence: str = "",
        meeting_link: str = "",
        attributes: list[str] | None = None,
        max_members: int = 6,
        area_label: str = "",
        lat: float | None = None,
        lng: float | None = None,
        creator_display_name: str | None = None,
        creator_willing_to_mentor: bool | None = None,
    ) -> dict[str, Any]:
        clean_title = _clean_text(title, 80)
        if len(clean_title) < 3:
            raise StudyError("Group title must be at least 3 characters.", 400)

        book_val = (book_focus or "big-book").strip().lower()
        if book_val not in VALID_BOOK_IDS:
            raise StudyError(f"Unsupported book focus: {book_val}", 400)

        sex_val = (sex_focus or "all").strip().lower()
        if sex_val not in VALID_GROUP_SEX_FOCUS:
            raise StudyError(f"Unsupported sex focus: {sex_val}", 400)

        fel_val = (fellowship or "any").strip().lower()
        if fel_val not in VALID_FELLOWSHIPS:
            raise StudyError(f"Unsupported fellowship: {fel_val}", 400)

        fmt_val = (study_format or "online").strip().lower()
        if fmt_val not in VALID_GROUP_FORMATS:
            raise StudyError(f"Unsupported study format: {fmt_val}", 400)

        max_m = max(2, min(20, int(max_members)))
        attrs_list = normalize_attributes(attributes)
        desc_clean = _clean_multiline(description, 600)
        reading_clean = _clean_text(current_reading, 120)
        cadence_clean = _clean_text(cadence, 120)
        link_clean = _validate_meeting_link(meeting_link)
        coarse_lat, coarse_lng = coarsen_coordinates(lat, lng)
        clean_area = sanitize_area_label(area_label)

        now = time.time()
        group_id = uuid4().hex[:12]

        with self._conn() as conn:
            mid = self._ensure_identity(conn, member_id, token)

            # Ensure creator has a minimal profile so their handle appears in the group.
            existing_prof = conn.execute(
                "SELECT member_id FROM study_profiles WHERE member_id = ?", (mid,)
            ).fetchone()
            if existing_prof is None:
                fallback_name = _clean_text(creator_display_name or "Study member", 40)
                if len(fallback_name) < 2:
                    fallback_name = "Study member"
                conn.execute(
                    """
                    INSERT INTO study_profiles (
                        member_id, display_name, willing_to_mentor, seeking_partner,
                        is_listed, sex, fellowship, study_format, books_json,
                        step_focus, attributes_json, availability, bio,
                        area_label, coarse_lat, coarse_lng, updated_at
                    ) VALUES (?, ?, ?, 1, 0, 'unspecified', ?, 'either', ?, 'any', '[]', '', '', ?, ?, ?, ?)
                    """,
                    (
                        mid,
                        fallback_name,
                        1 if creator_willing_to_mentor else 0,
                        fel_val,
                        json.dumps([book_val]),
                        clean_area,
                        coarse_lat,
                        coarse_lng,
                        now,
                    ),
                )

            conn.execute(
                """
                INSERT INTO study_groups (
                    id, creator_id, title, description, book_focus, current_reading,
                    sex_focus, fellowship, study_format, cadence, meeting_link,
                    attributes_json, max_members, is_open,
                    area_label, coarse_lat, coarse_lng, created_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?, ?, ?, ?)
                """,
                (
                    group_id,
                    mid,
                    clean_title,
                    desc_clean,
                    book_val,
                    reading_clean,
                    sex_val,
                    fel_val,
                    fmt_val,
                    cadence_clean,
                    link_clean,
                    json.dumps(attrs_list),
                    max_m,
                    clean_area,
                    coarse_lat,
                    coarse_lng,
                    now,
                    now,
                ),
            )
            conn.execute(
                """
                INSERT INTO study_group_members (group_id, member_id, role, joined_at)
                VALUES (?, ?, 'organizer', ?)
                """,
                (group_id, mid, now),
            )
            row = conn.execute(
                "SELECT * FROM study_groups WHERE id = ?", (group_id,)
            ).fetchone()
            group, _ = self._serialize_group(
                conn, row, requester_id=mid, include_member_secrets=True
            )
            return group

    def list_groups(
        self,
        *,
        sex_focus: str | None = None,
        fellowship: str | None = None,
        study_format: str | None = None,
        book_focus: str | None = None,
        attributes: list[str] | None = None,
        has_mentor: bool = False,
        open_only: bool = True,
        q: str | None = None,
        lat: float | None = None,
        lng: float | None = None,
        radius_mi: float | None = None,
        requester_id: str | None = None,
        limit: int = 60,
    ) -> dict[str, Any]:
        origin = coarsen_coordinates(lat, lng)
        req_attrs = set(normalize_attributes(attributes))
        q_lower = (q or "").strip().lower()
        sex_f = (sex_focus or "").strip().lower()
        fel_f = (fellowship or "").strip().lower()
        fmt_f = (study_format or "").strip().lower()
        book_f = (book_focus or "").strip().lower()

        with self._conn() as conn:
            rows = conn.execute(
                "SELECT * FROM study_groups ORDER BY updated_at DESC"
            ).fetchall()

            scored: list[tuple[int, int, float, dict[str, Any]]] = []
            for row in rows:
                if sex_f and sex_f not in ("any",):
                    # If caller asks for women/men/non_binary, show matching focus
                    # (or 'all' when caller asks for 'all').
                    if row["sex_focus"] != sex_f:
                        continue
                if fel_f and fel_f != "any":
                    if row["fellowship"] not in (fel_f, "any"):
                        continue
                if fmt_f and fmt_f not in ("all", "any"):
                    if row["study_format"] != fmt_f and row["study_format"] != "hybrid":
                        continue
                if book_f and book_f not in ("all", "any") and row["book_focus"] != book_f:
                    continue

                attrs_list = json.loads(row["attributes_json"] or "[]")
                if req_attrs and not req_attrs.issubset(set(attrs_list)):
                    continue

                if q_lower:
                    haystack = " ".join(
                        [
                            row["title"] or "",
                            row["description"] or "",
                            row["current_reading"] or "",
                            row["cadence"] or "",
                            row["area_label"] or "",
                            row["book_focus"] or "",
                            " ".join(attrs_list),
                        ]
                    ).lower()
                    if q_lower not in haystack:
                        continue

                if origin[0] is not None and origin[1] is not None and radius_mi is not None:
                    if row["coarse_lat"] is None or row["coarse_lng"] is None:
                        continue
                    dist = haversine_mi(
                        origin[0], origin[1], row["coarse_lat"], row["coarse_lng"]
                    )
                    if dist > radius_mi:
                        continue

                item, band_rank = self._serialize_group(
                    conn,
                    row,
                    requester_id=requester_id,
                    origin=origin,
                    include_member_secrets=False,
                )
                if item["member_count"] == 0:
                    continue
                if open_only and not item["is_open"]:
                    continue
                if has_mentor and not item["has_mentor"]:
                    continue

                mentor_rank = 0 if item["has_mentor"] else 1
                scored.append((band_rank, mentor_rank, -float(item["updated_at"]), item))

        scored.sort(key=lambda t: (t[0], t[1], t[2]))
        groups = [t[3] for t in scored[: max(1, min(limit, 100))]]
        return {
            "groups": groups,
            "count": len(groups),
            "purpose_notice": NON_SPONSORSHIP_NOTICE,
        }

    def get_group(
        self,
        group_id: str,
        *,
        requester_id: str | None = None,
        lat: float | None = None,
        lng: float | None = None,
    ) -> dict[str, Any]:
        origin = coarsen_coordinates(lat, lng)
        with self._conn() as conn:
            row = conn.execute(
                "SELECT * FROM study_groups WHERE id = ?", (group_id,)
            ).fetchone()
            if row is None:
                raise StudyError("Study group not found.", 404)
            group, _ = self._serialize_group(
                conn,
                row,
                requester_id=requester_id,
                origin=origin,
                include_member_secrets=True,
            )
            return group

    def update_group(
        self,
        group_id: str,
        member_id: str,
        token: str,
        *,
        title: str | None = None,
        description: str | None = None,
        book_focus: str | None = None,
        current_reading: str | None = None,
        sex_focus: str | None = None,
        fellowship: str | None = None,
        study_format: str | None = None,
        cadence: str | None = None,
        meeting_link: str | None = None,
        attributes: list[str] | None = None,
        max_members: int | None = None,
        is_open: bool | None = None,
    ) -> dict[str, Any]:
        with self._conn() as conn:
            mid = self._ensure_identity(conn, member_id, token)
            row = conn.execute(
                "SELECT * FROM study_groups WHERE id = ?", (group_id,)
            ).fetchone()
            if row is None:
                raise StudyError("Study group not found.", 404)
            org = conn.execute(
                "SELECT role FROM study_group_members WHERE group_id = ? AND member_id = ?",
                (group_id, mid),
            ).fetchone()
            if org is None or org["role"] != "organizer":
                raise StudyError("Only a group organizer can edit this group.", 403)

            updates: dict[str, Any] = {}
            if title is not None:
                clean_title = _clean_text(title, 80)
                if len(clean_title) < 3:
                    raise StudyError("Group title must be at least 3 characters.", 400)
                updates["title"] = clean_title
            if description is not None:
                updates["description"] = _clean_multiline(description, 600)
            if book_focus is not None:
                bv = book_focus.strip().lower()
                if bv not in VALID_BOOK_IDS:
                    raise StudyError(f"Unsupported book focus: {bv}", 400)
                updates["book_focus"] = bv
            if current_reading is not None:
                updates["current_reading"] = _clean_text(current_reading, 120)
            if sex_focus is not None:
                sv = sex_focus.strip().lower()
                if sv not in VALID_GROUP_SEX_FOCUS:
                    raise StudyError(f"Unsupported sex focus: {sv}", 400)
                updates["sex_focus"] = sv
            if fellowship is not None:
                fv = fellowship.strip().lower()
                if fv not in VALID_FELLOWSHIPS:
                    raise StudyError(f"Unsupported fellowship: {fv}", 400)
                updates["fellowship"] = fv
            if study_format is not None:
                fmv = study_format.strip().lower()
                if fmv not in VALID_GROUP_FORMATS:
                    raise StudyError(f"Unsupported study format: {fmv}", 400)
                updates["study_format"] = fmv
            if cadence is not None:
                updates["cadence"] = _clean_text(cadence, 120)
            if meeting_link is not None:
                updates["meeting_link"] = _validate_meeting_link(meeting_link)
            if attributes is not None:
                updates["attributes_json"] = json.dumps(normalize_attributes(attributes))
            if max_members is not None:
                updates["max_members"] = max(2, min(20, int(max_members)))
            if is_open is not None:
                updates["is_open"] = 1 if is_open else 0

            if updates:
                updates["updated_at"] = time.time()
                cols = ", ".join(f"{k} = ?" for k in updates)
                conn.execute(
                    f"UPDATE study_groups SET {cols} WHERE id = ?",
                    [*updates.values(), group_id],
                )
            updated_row = conn.execute(
                "SELECT * FROM study_groups WHERE id = ?", (group_id,)
            ).fetchone()
            group, _ = self._serialize_group(
                conn, updated_row, requester_id=mid, include_member_secrets=True
            )
            return group

    def join_group(
        self,
        group_id: str,
        member_id: str,
        token: str,
        *,
        display_name: str | None = None,
    ) -> dict[str, Any]:
        now = time.time()
        with self._conn() as conn:
            mid = self._ensure_identity(conn, member_id, token)
            row = conn.execute(
                "SELECT * FROM study_groups WHERE id = ?", (group_id,)
            ).fetchone()
            if row is None:
                raise StudyError("Study group not found.", 404)

            already = conn.execute(
                "SELECT 1 FROM study_group_members WHERE group_id = ? AND member_id = ?",
                (group_id, mid),
            ).fetchone()
            if already is None:
                if not row["is_open"]:
                    raise StudyError("This study group is not accepting new members right now.", 409)
                count = conn.execute(
                    "SELECT COUNT(*) FROM study_group_members WHERE group_id = ?",
                    (group_id,),
                ).fetchone()[0]
                if count >= int(row["max_members"]):
                    raise StudyError("This study group is currently full.", 409)

                existing_prof = conn.execute(
                    "SELECT member_id FROM study_profiles WHERE member_id = ?", (mid,)
                ).fetchone()
                if existing_prof is None:
                    fallback = _clean_text(display_name or "Study member", 40)
                    if len(fallback) < 2:
                        fallback = "Study member"
                    conn.execute(
                        """
                        INSERT INTO study_profiles (
                            member_id, display_name, willing_to_mentor, seeking_partner,
                            is_listed, sex, fellowship, study_format, books_json,
                            step_focus, attributes_json, availability, bio,
                            area_label, coarse_lat, coarse_lng, updated_at
                        ) VALUES (?, ?, 0, 1, 0, 'unspecified', 'any', 'either', '["big-book"]', 'any', '[]', '', '', '', NULL, NULL, ?)
                        """,
                        (mid, fallback, now),
                    )
                conn.execute(
                    "INSERT INTO study_group_members (group_id, member_id, role, joined_at) "
                    "VALUES (?, ?, 'member', ?)",
                    (group_id, mid, now),
                )
                conn.execute(
                    "UPDATE study_groups SET updated_at = ? WHERE id = ?",
                    (now, group_id),
                )
            updated_row = conn.execute(
                "SELECT * FROM study_groups WHERE id = ?", (group_id,)
            ).fetchone()
            group, _ = self._serialize_group(
                conn, updated_row, requester_id=mid, include_member_secrets=True
            )
            return group

    def leave_group(self, group_id: str, member_id: str, token: str) -> dict[str, Any]:
        now = time.time()
        with self._conn() as conn:
            mid = self._ensure_identity(conn, member_id, token)
            membership = conn.execute(
                "SELECT role FROM study_group_members WHERE group_id = ? AND member_id = ?",
                (group_id, mid),
            ).fetchone()
            if membership is None:
                raise StudyError("You are not a member of this group.", 404)

            conn.execute(
                "DELETE FROM study_group_members WHERE group_id = ? AND member_id = ?",
                (group_id, mid),
            )
            remaining = conn.execute(
                "SELECT member_id, role FROM study_group_members WHERE group_id = ? ORDER BY joined_at ASC",
                (group_id,),
            ).fetchall()
            if not remaining:
                conn.execute("DELETE FROM study_groups WHERE id = ?", (group_id,))
                return {"left": True, "group_archived": True}

            if membership["role"] == "organizer" and not any(
                r["role"] == "organizer" for r in remaining
            ):
                conn.execute(
                    "UPDATE study_group_members SET role = 'organizer' "
                    "WHERE group_id = ? AND member_id = ?",
                    (group_id, remaining[0]["member_id"]),
                )
            conn.execute(
                "UPDATE study_groups SET updated_at = ? WHERE id = ?",
                (now, group_id),
            )
            return {"left": True, "group_archived": False}

    def post_group_message(
        self,
        group_id: str,
        member_id: str,
        token: str,
        *,
        body: str,
        passage_ref: str = "",
    ) -> dict[str, Any]:
        clean_body = _clean_multiline(body, 1500)
        if not clean_body:
            raise StudyError("Message cannot be empty.", 400)
        clean_ref = _clean_text(passage_ref, 120)
        now = time.time()

        with self._conn() as conn:
            mid = self._ensure_identity(conn, member_id, token)
            membership = conn.execute(
                "SELECT 1 FROM study_group_members WHERE group_id = ? AND member_id = ?",
                (group_id, mid),
            ).fetchone()
            if membership is None:
                raise StudyError("Join this study group to share book study notes.", 403)

            prof = conn.execute(
                "SELECT display_name FROM study_profiles WHERE member_id = ?", (mid,)
            ).fetchone()
            author_name = prof["display_name"] if prof else "Study member"
            msg_id = uuid4().hex[:14]
            conn.execute(
                """
                INSERT INTO study_group_messages (
                    id, group_id, member_id, author_name, passage_ref, body, created_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                (msg_id, group_id, mid, author_name, clean_ref, clean_body, now),
            )
            conn.execute(
                "UPDATE study_groups SET updated_at = ? WHERE id = ?",
                (now, group_id),
            )
        return {
            "id": msg_id,
            "group_id": group_id,
            "member_id": mid,
            "author_name": author_name,
            "passage_ref": clean_ref,
            "body": clean_body,
            "created_at": now,
        }

    # ── Study Requests (Mentor / Study Partner matching -> auto-forms group) ─

    def create_study_request(
        self,
        from_member_id: str,
        token: str,
        *,
        to_member_id: str,
        book_focus: str = "big-book",
        note: str = "",
        from_display_name: str | None = None,
    ) -> dict[str, Any]:
        target_id = _validate_member_id(to_member_id)
        book_val = (book_focus or "big-book").strip().lower()
        if book_val not in VALID_BOOK_IDS:
            raise StudyError(f"Unsupported book focus: {book_val}", 400)
        clean_note = _clean_multiline(note, 400)
        now = time.time()

        with self._conn() as conn:
            mid = self._ensure_identity(conn, from_member_id, token)
            if mid == target_id:
                raise StudyError("You cannot send a study request to yourself.", 400)

            target_prof = conn.execute(
                "SELECT * FROM study_profiles WHERE member_id = ? AND is_listed = 1",
                (target_id,),
            ).fetchone()
            if target_prof is None:
                raise StudyError("That study partner profile is no longer available.", 404)

            existing_prof = conn.execute(
                "SELECT member_id FROM study_profiles WHERE member_id = ?", (mid,)
            ).fetchone()
            if existing_prof is None:
                fallback = _clean_text(from_display_name or "Study member", 40)
                if len(fallback) < 2:
                    fallback = "Study member"
                conn.execute(
                    """
                    INSERT INTO study_profiles (
                        member_id, display_name, willing_to_mentor, seeking_partner,
                        is_listed, sex, fellowship, study_format, books_json,
                        step_focus, attributes_json, availability, bio,
                        area_label, coarse_lat, coarse_lng, updated_at
                    ) VALUES (?, ?, 0, 1, 0, 'unspecified', 'any', 'either', ?, 'any', '[]', '', '', '', NULL, NULL, ?)
                    """,
                    (mid, fallback, json.dumps([book_val]), now),
                )

            dup = conn.execute(
                """
                SELECT id FROM study_requests
                WHERE from_member_id = ? AND to_member_id = ? AND status = 'pending'
                """,
                (mid, target_id),
            ).fetchone()
            if dup is not None:
                raise StudyError(
                    "You already have a pending study request with this member.", 409
                )

            req_id = uuid4().hex[:12]
            conn.execute(
                """
                INSERT INTO study_requests (
                    id, from_member_id, to_member_id, book_focus, note,
                    status, formed_group_id, created_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, 'pending', NULL, ?, ?)
                """,
                (req_id, mid, target_id, book_val, clean_note, now, now),
            )
            return self._serialize_request(conn, req_id)

    def respond_study_request(
        self,
        request_id: str,
        member_id: str,
        token: str,
        *,
        action: str,
    ) -> dict[str, Any]:
        act = (action or "").strip().lower()
        if act not in ("accept", "decline", "cancel"):
            raise StudyError("Action must be accept, decline, or cancel.", 400)
        now = time.time()

        with self._conn() as conn:
            mid = self._ensure_identity(conn, member_id, token)
            req = conn.execute(
                "SELECT * FROM study_requests WHERE id = ?", (request_id,)
            ).fetchone()
            if req is None:
                raise StudyError("Study request not found.", 404)
            if req["status"] != "pending":
                raise StudyError(f"This request is already {req['status']}.", 409)

            if act == "cancel":
                if req["from_member_id"] != mid:
                    raise StudyError("Only the sender can cancel this request.", 403)
                conn.execute(
                    "UPDATE study_requests SET status = 'cancelled', updated_at = ? WHERE id = ?",
                    (now, request_id),
                )
                return {"request": self._serialize_request(conn, request_id), "group": None}

            if req["to_member_id"] != mid:
                raise StudyError("Only the recipient can accept or decline this request.", 403)

            if act == "decline":
                conn.execute(
                    "UPDATE study_requests SET status = 'declined', updated_at = ? WHERE id = ?",
                    (now, request_id),
                )
                return {"request": self._serialize_request(conn, request_id), "group": None}

            # Accept -> auto-form a dedicated peer study group with both members!
            from_prof = conn.execute(
                "SELECT * FROM study_profiles WHERE member_id = ?",
                (req["from_member_id"],),
            ).fetchone()
            to_prof = conn.execute(
                "SELECT * FROM study_profiles WHERE member_id = ?",
                (req["to_member_id"],),
            ).fetchone()

            from_name = from_prof["display_name"] if from_prof else "Study partner"
            to_name = to_prof["display_name"] if to_prof else "Study mentor"
            book_val = req["book_focus"] or "big-book"
            book_label = next(
                (b["label"] for b in STUDY_BOOKS if b["id"] == book_val),
                "12-Step Literature",
            )
            group_id = uuid4().hex[:12]
            group_title = _clean_text(f"{to_name} & {from_name} · Step Study", 80)

            # Inherit shared attributes & coarse area from recipient if available
            shared_attrs: list[str] = []
            if to_prof and from_prof:
                a1 = set(json.loads(to_prof["attributes_json"] or "[]"))
                a2 = set(json.loads(from_prof["attributes_json"] or "[]"))
                shared_attrs = sorted(a1 & a2)[:10]

            area_label = (to_prof["area_label"] if to_prof else "") or ""
            c_lat = to_prof["coarse_lat"] if to_prof else None
            c_lng = to_prof["coarse_lng"] if to_prof else None
            fel = (to_prof["fellowship"] if to_prof else "any") or "any"

            conn.execute(
                """
                INSERT INTO study_groups (
                    id, creator_id, title, description, book_focus, current_reading,
                    sex_focus, fellowship, study_format, cadence, meeting_link,
                    attributes_json, max_members, is_open,
                    area_label, coarse_lat, coarse_lng, created_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, '', 'all', ?, 'online', '', '', ?, 2, 0, ?, ?, ?, ?, ?)
                """,
                (
                    group_id,
                    mid,
                    group_title,
                    f"Peer book study space for {book_label}. Open the group settings anytime if you want to invite more study partners.",
                    book_val,
                    fel,
                    json.dumps(shared_attrs),
                    area_label,
                    c_lat,
                    c_lng,
                    now,
                    now,
                ),
            )
            conn.execute(
                "INSERT INTO study_group_members (group_id, member_id, role, joined_at) "
                "VALUES (?, ?, 'organizer', ?)",
                (group_id, req["to_member_id"], now),
            )
            conn.execute(
                "INSERT INTO study_group_members (group_id, member_id, role, joined_at) "
                "VALUES (?, ?, 'member', ?)",
                (group_id, req["from_member_id"], now),
            )
            if req["note"]:
                conn.execute(
                    """
                    INSERT INTO study_group_messages (
                        id, group_id, member_id, author_name, passage_ref, body, created_at
                    ) VALUES (?, ?, ?, ?, '', ?, ?)
                    """,
                    (
                        uuid4().hex[:14],
                        group_id,
                        req["from_member_id"],
                        from_name,
                        req["note"],
                        now,
                    ),
                )

            conn.execute(
                "UPDATE study_requests SET status = 'accepted', formed_group_id = ?, updated_at = ? "
                "WHERE id = ?",
                (group_id, now, request_id),
            )
            group_row = conn.execute(
                "SELECT * FROM study_groups WHERE id = ?", (group_id,)
            ).fetchone()
            group, _ = self._serialize_group(
                conn, group_row, requester_id=mid, include_member_secrets=True
            )
            return {"request": self._serialize_request(conn, request_id), "group": group}

    def _serialize_request(
        self, conn: sqlite3.Connection, request_id: str
    ) -> dict[str, Any]:
        row = conn.execute(
            """
            SELECT r.*,
                   COALESCE(fp.display_name, 'Study member') AS from_name,
                   COALESCE(fp.willing_to_mentor, 0) AS from_mentor,
                   COALESCE(fp.area_label, '') AS from_area,
                   COALESCE(tp.display_name, 'Study member') AS to_name,
                   COALESCE(tp.willing_to_mentor, 0) AS to_mentor,
                   COALESCE(tp.area_label, '') AS to_area
            FROM study_requests r
            LEFT JOIN study_profiles fp ON fp.member_id = r.from_member_id
            LEFT JOIN study_profiles tp ON tp.member_id = r.to_member_id
            WHERE r.id = ?
            """,
            (request_id,),
        ).fetchone()
        return {
            "id": row["id"],
            "from_member_id": row["from_member_id"],
            "from_display_name": row["from_name"],
            "from_willing_to_mentor": bool(row["from_mentor"]),
            "from_area_label": row["from_area"] or "",
            "to_member_id": row["to_member_id"],
            "to_display_name": row["to_name"],
            "to_willing_to_mentor": bool(row["to_mentor"]),
            "to_area_label": row["to_area"] or "",
            "book_focus": row["book_focus"],
            "note": row["note"] or "",
            "status": row["status"],
            "formed_group_id": row["formed_group_id"],
            "created_at": row["created_at"],
            "updated_at": row["updated_at"],
        }

    # ── Member dashboard ("My Study") ────────────────────────────────────────

    def get_me(self, member_id: str, token: str) -> dict[str, Any]:
        with self._conn() as conn:
            mid = self._ensure_identity(conn, member_id, token)

            prof_row = conn.execute(
                "SELECT * FROM study_profiles WHERE member_id = ?", (mid,)
            ).fetchone()
            profile = (
                self._serialize_profile(prof_row, include_private_flags=True)[0]
                if prof_row is not None
                else None
            )

            group_rows = conn.execute(
                """
                SELECT g.*
                FROM study_groups g
                JOIN study_group_members m ON m.group_id = g.id
                WHERE m.member_id = ?
                ORDER BY g.updated_at DESC
                """,
                (mid,),
            ).fetchall()
            groups = [
                self._serialize_group(
                    conn, gr, requester_id=mid, include_member_secrets=False
                )[0]
                for gr in group_rows
            ]

            in_rows = conn.execute(
                "SELECT id FROM study_requests WHERE to_member_id = ? ORDER BY updated_at DESC LIMIT 50",
                (mid,),
            ).fetchall()
            out_rows = conn.execute(
                "SELECT id FROM study_requests WHERE from_member_id = ? ORDER BY updated_at DESC LIMIT 50",
                (mid,),
            ).fetchall()

            return {
                "member_id": mid,
                "profile": profile,
                "groups": groups,
                "incoming_requests": [
                    self._serialize_request(conn, r["id"]) for r in in_rows
                ],
                "outgoing_requests": [
                    self._serialize_request(conn, r["id"]) for r in out_rows
                ],
                "purpose_notice": NON_SPONSORSHIP_NOTICE,
            }

    # ── Safety reporting ─────────────────────────────────────────────────────

    def report_concern(
        self,
        member_id: str,
        token: str,
        *,
        target_type: str,
        target_id: str,
        reason: str,
    ) -> dict[str, Any]:
        ttype = (target_type or "").strip().lower()
        if ttype not in ("profile", "group", "message"):
            raise StudyError("target_type must be profile, group, or message.", 400)
        tid = _clean_text(target_id, 80)
        if not tid:
            raise StudyError("target_id is required.", 400)
        clean_reason = _clean_multiline(reason, 500)
        if len(clean_reason) < 3:
            raise StudyError("Please include a brief reason for the report.", 400)

        now = time.time()
        rep_id = uuid4().hex[:12]
        with self._conn() as conn:
            mid = self._ensure_identity(conn, member_id, token)
            conn.execute(
                """
                INSERT INTO study_reports (id, reporter_id, target_type, target_id, reason, created_at)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                (rep_id, mid, ttype, tid, clean_reason, now),
            )
        return {"id": rep_id, "recorded": True}
