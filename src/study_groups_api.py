"""FastAPI router for 12-step peer study mentors & self-forming study groups."""

from __future__ import annotations

import os
from typing import Any, Awaitable, Callable

from fastapi import APIRouter, Header, HTTPException, Query
from pydantic import BaseModel, Field

from src.study_groups import (
    StudyError,
    StudyGroupStore,
    get_meta,
    normalize_attributes,
    sanitize_area_label,
)

router = APIRouter(prefix="/api/study", tags=["step-study"])

_store_cache: tuple[str, StudyGroupStore] | None = None
_geocode_fn: Callable[[str], Awaitable[dict[str, Any] | None]] | None = None


def configure_geocoder(
    fn: Callable[[str], Awaitable[dict[str, Any] | None]] | None,
) -> None:
    """Inject the server's cached Nominatim geocoder (optional)."""
    global _geocode_fn
    _geocode_fn = fn


def get_store() -> StudyGroupStore:
    """Return a store for the current STUDY_GROUPS_DB_PATH env var."""
    global _store_cache
    db_path = os.environ.get("STUDY_GROUPS_DB_PATH", "study_groups.db")
    if _store_cache is None or _store_cache[0] != db_path:
        _store_cache = (db_path, StudyGroupStore(db_path=db_path))
    return _store_cache[1]


def _raise_http(exc: StudyError) -> None:
    raise HTTPException(status_code=exc.status_code, detail=exc.message) from exc


def _require_headers(
    x_study_member_id: str | None, x_study_token: str | None
) -> tuple[str, str]:
    if not x_study_member_id or not x_study_token:
        raise HTTPException(
            status_code=401,
            detail="Missing X-Study-Member-Id or X-Study-Token header.",
        )
    return x_study_member_id, x_study_token


async def _resolve_area(
    *,
    location_query: str | None,
    area_label: str | None,
    lat: float | None,
    lng: float | None,
) -> tuple[str, float | None, float | None]:
    """Resolve optional city/region text via geocoder and immediately sanitize."""
    label = area_label or ""
    out_lat = lat
    out_lng = lng
    q = (location_query or "").strip()
    if q and (out_lat is None or out_lng is None) and _geocode_fn is not None:
        try:
            geo = await _geocode_fn(q)
        except Exception as exc:
            raise HTTPException(
                status_code=502, detail=f"Area lookup failed: {exc}"
            ) from exc
        if geo is None:
            raise HTTPException(
                status_code=404, detail="Could not find that city or region."
            )
        out_lat = float(geo["lat"])
        out_lng = float(geo["lng"])
        label = label or str(geo.get("label") or q)
    return sanitize_area_label(label), out_lat, out_lng


# ── Request schemas ──────────────────────────────────────────────────────────


class ProfileUpsertBody(BaseModel):
    display_name: str = Field(..., min_length=2, max_length=40)
    willing_to_mentor: bool = False
    seeking_partner: bool = True
    is_listed: bool = True
    sex: str = "unspecified"
    fellowship: str = "any"
    study_format: str = "either"
    books: list[str] = Field(default_factory=lambda: ["big-book"])
    step_focus: str = "any"
    attributes: list[str] = Field(default_factory=list)
    availability: str = ""
    bio: str = ""
    area_label: str = ""
    location_query: str | None = None
    lat: float | None = None
    lng: float | None = None
    clear_area: bool = False


class GroupCreateBody(BaseModel):
    title: str = Field(..., min_length=3, max_length=80)
    description: str = ""
    book_focus: str = "big-book"
    current_reading: str = ""
    sex_focus: str = "all"
    fellowship: str = "any"
    study_format: str = "online"
    cadence: str = ""
    meeting_link: str = ""
    attributes: list[str] = Field(default_factory=list)
    max_members: int = Field(default=6, ge=2, le=20)
    area_label: str = ""
    location_query: str | None = None
    lat: float | None = None
    lng: float | None = None
    creator_display_name: str | None = None
    creator_willing_to_mentor: bool | None = None


class GroupUpdateBody(BaseModel):
    title: str | None = None
    description: str | None = None
    book_focus: str | None = None
    current_reading: str | None = None
    sex_focus: str | None = None
    fellowship: str | None = None
    study_format: str | None = None
    cadence: str | None = None
    meeting_link: str | None = None
    attributes: list[str] | None = None
    max_members: int | None = Field(default=None, ge=2, le=20)
    is_open: bool | None = None


class GroupJoinBody(BaseModel):
    display_name: str | None = None


class GroupMessageBody(BaseModel):
    body: str = Field(..., min_length=1, max_length=1500)
    passage_ref: str = Field(default="", max_length=120)


class StudyRequestCreateBody(BaseModel):
    to_member_id: str = Field(..., min_length=8, max_length=80)
    book_focus: str = "big-book"
    note: str = Field(default="", max_length=400)
    from_display_name: str | None = None


class StudyRequestRespondBody(BaseModel):
    action: str = Field(..., pattern="^(accept|decline|cancel)$")


class StudyReportBody(BaseModel):
    target_type: str = Field(..., pattern="^(profile|group|message)$")
    target_id: str = Field(..., min_length=1, max_length=80)
    reason: str = Field(..., min_length=3, max_length=500)


# ── Routes ───────────────────────────────────────────────────────────────────


@router.get("/meta")
def study_meta():
    return get_meta()


@router.get("/me")
def study_me(
    x_study_member_id: str | None = Header(default=None),
    x_study_token: str | None = Header(default=None),
):
    mid, tok = _require_headers(x_study_member_id, x_study_token)
    try:
        return get_store().get_me(mid, tok)
    except StudyError as exc:
        _raise_http(exc)


@router.put("/profile")
async def upsert_study_profile(
    body: ProfileUpsertBody,
    x_study_member_id: str | None = Header(default=None),
    x_study_token: str | None = Header(default=None),
):
    mid, tok = _require_headers(x_study_member_id, x_study_token)
    area_label = body.area_label
    lat = body.lat
    lng = body.lng
    if not body.clear_area and (body.location_query or (lat is not None and lng is not None)):
        area_label, lat, lng = await _resolve_area(
            location_query=body.location_query,
            area_label=body.area_label,
            lat=lat,
            lng=lng,
        )
    try:
        profile = get_store().upsert_profile(
            mid,
            tok,
            display_name=body.display_name,
            willing_to_mentor=body.willing_to_mentor,
            seeking_partner=body.seeking_partner,
            is_listed=body.is_listed,
            sex=body.sex,
            fellowship=body.fellowship,
            study_format=body.study_format,
            books=body.books,
            step_focus=body.step_focus,
            attributes=body.attributes,
            availability=body.availability,
            bio=body.bio,
            area_label=area_label,
            lat=lat,
            lng=lng,
            clear_area=body.clear_area,
        )
        return {"profile": profile}
    except StudyError as exc:
        _raise_http(exc)


@router.delete("/profile")
def delete_study_profile(
    x_study_member_id: str | None = Header(default=None),
    x_study_token: str | None = Header(default=None),
):
    mid, tok = _require_headers(x_study_member_id, x_study_token)
    try:
        return get_store().delete_profile(mid, tok)
    except StudyError as exc:
        _raise_http(exc)


@router.get("/profiles")
def list_study_profiles(
    mentors_only: bool = Query(default=False),
    sex: str | None = Query(default=None, max_length=32),
    fellowship: str | None = Query(default=None, max_length=32),
    study_format: str | None = Query(default=None, max_length=32),
    book: str | None = Query(default=None, max_length=40),
    step_focus: str | None = Query(default=None, max_length=40),
    attributes: str | None = Query(default=None, max_length=400),
    q: str | None = Query(default=None, max_length=120),
    lat: float | None = Query(default=None),
    lng: float | None = Query(default=None),
    radius_mi: float | None = Query(default=None, ge=10.0, le=500.0),
    limit: int = Query(default=60, ge=1, le=100),
    x_study_member_id: str | None = Header(default=None),
    x_study_token: str | None = Header(default=None),
):
    store = get_store()
    requester_id = store.verify_optional_identity(x_study_member_id, x_study_token)
    attr_list = normalize_attributes(attributes) if attributes else None
    return store.list_profiles(
        mentors_only=mentors_only,
        sex=sex,
        fellowship=fellowship,
        study_format=study_format,
        book=book,
        step_focus=step_focus,
        attributes=attr_list,
        q=q,
        lat=lat,
        lng=lng,
        radius_mi=radius_mi,
        exclude_member_id=requester_id,
        limit=limit,
    )


@router.get("/groups")
def list_study_groups(
    sex_focus: str | None = Query(default=None, max_length=32),
    fellowship: str | None = Query(default=None, max_length=32),
    study_format: str | None = Query(default=None, max_length=32),
    book_focus: str | None = Query(default=None, max_length=40),
    attributes: str | None = Query(default=None, max_length=400),
    has_mentor: bool = Query(default=False),
    open_only: bool = Query(default=True),
    q: str | None = Query(default=None, max_length=120),
    lat: float | None = Query(default=None),
    lng: float | None = Query(default=None),
    radius_mi: float | None = Query(default=None, ge=10.0, le=500.0),
    limit: int = Query(default=60, ge=1, le=100),
    x_study_member_id: str | None = Header(default=None),
    x_study_token: str | None = Header(default=None),
):
    store = get_store()
    requester_id = store.verify_optional_identity(x_study_member_id, x_study_token)
    attr_list = normalize_attributes(attributes) if attributes else None
    return store.list_groups(
        sex_focus=sex_focus,
        fellowship=fellowship,
        study_format=study_format,
        book_focus=book_focus,
        attributes=attr_list,
        has_mentor=has_mentor,
        open_only=open_only,
        q=q,
        lat=lat,
        lng=lng,
        radius_mi=radius_mi,
        requester_id=requester_id,
        limit=limit,
    )


@router.post("/groups")
async def create_study_group(
    body: GroupCreateBody,
    x_study_member_id: str | None = Header(default=None),
    x_study_token: str | None = Header(default=None),
):
    mid, tok = _require_headers(x_study_member_id, x_study_token)
    area_label = body.area_label
    lat = body.lat
    lng = body.lng
    if body.location_query or (lat is not None and lng is not None):
        area_label, lat, lng = await _resolve_area(
            location_query=body.location_query,
            area_label=body.area_label,
            lat=lat,
            lng=lng,
        )
    try:
        group = get_store().create_group(
            mid,
            tok,
            title=body.title,
            description=body.description,
            book_focus=body.book_focus,
            current_reading=body.current_reading,
            sex_focus=body.sex_focus,
            fellowship=body.fellowship,
            study_format=body.study_format,
            cadence=body.cadence,
            meeting_link=body.meeting_link,
            attributes=body.attributes,
            max_members=body.max_members,
            area_label=area_label,
            lat=lat,
            lng=lng,
            creator_display_name=body.creator_display_name,
            creator_willing_to_mentor=body.creator_willing_to_mentor,
        )
        return {"group": group}
    except StudyError as exc:
        _raise_http(exc)


@router.get("/groups/{group_id}")
def get_study_group(
    group_id: str,
    lat: float | None = Query(default=None),
    lng: float | None = Query(default=None),
    x_study_member_id: str | None = Header(default=None),
    x_study_token: str | None = Header(default=None),
):
    store = get_store()
    requester_id = store.verify_optional_identity(x_study_member_id, x_study_token)
    try:
        return {
            "group": store.get_group(
                group_id, requester_id=requester_id, lat=lat, lng=lng
            )
        }
    except StudyError as exc:
        _raise_http(exc)


@router.patch("/groups/{group_id}")
def update_study_group(
    group_id: str,
    body: GroupUpdateBody,
    x_study_member_id: str | None = Header(default=None),
    x_study_token: str | None = Header(default=None),
):
    mid, tok = _require_headers(x_study_member_id, x_study_token)
    try:
        group = get_store().update_group(
            group_id,
            mid,
            tok,
            title=body.title,
            description=body.description,
            book_focus=body.book_focus,
            current_reading=body.current_reading,
            sex_focus=body.sex_focus,
            fellowship=body.fellowship,
            study_format=body.study_format,
            cadence=body.cadence,
            meeting_link=body.meeting_link,
            attributes=body.attributes,
            max_members=body.max_members,
            is_open=body.is_open,
        )
        return {"group": group}
    except StudyError as exc:
        _raise_http(exc)


@router.post("/groups/{group_id}/join")
def join_study_group(
    group_id: str,
    body: GroupJoinBody | None = None,
    x_study_member_id: str | None = Header(default=None),
    x_study_token: str | None = Header(default=None),
):
    mid, tok = _require_headers(x_study_member_id, x_study_token)
    try:
        group = get_store().join_group(
            group_id,
            mid,
            tok,
            display_name=body.display_name if body else None,
        )
        return {"group": group}
    except StudyError as exc:
        _raise_http(exc)


@router.post("/groups/{group_id}/leave")
def leave_study_group(
    group_id: str,
    x_study_member_id: str | None = Header(default=None),
    x_study_token: str | None = Header(default=None),
):
    mid, tok = _require_headers(x_study_member_id, x_study_token)
    try:
        return get_store().leave_group(group_id, mid, tok)
    except StudyError as exc:
        _raise_http(exc)


@router.post("/groups/{group_id}/messages")
def post_study_group_message(
    group_id: str,
    body: GroupMessageBody,
    x_study_member_id: str | None = Header(default=None),
    x_study_token: str | None = Header(default=None),
):
    mid, tok = _require_headers(x_study_member_id, x_study_token)
    try:
        msg = get_store().post_group_message(
            group_id,
            mid,
            tok,
            body=body.body,
            passage_ref=body.passage_ref,
        )
        return {"message": msg}
    except StudyError as exc:
        _raise_http(exc)


@router.post("/requests")
def create_study_request(
    body: StudyRequestCreateBody,
    x_study_member_id: str | None = Header(default=None),
    x_study_token: str | None = Header(default=None),
):
    mid, tok = _require_headers(x_study_member_id, x_study_token)
    try:
        req = get_store().create_study_request(
            mid,
            tok,
            to_member_id=body.to_member_id,
            book_focus=body.book_focus,
            note=body.note,
            from_display_name=body.from_display_name,
        )
        return {"request": req}
    except StudyError as exc:
        _raise_http(exc)


@router.post("/requests/{request_id}/respond")
def respond_study_request(
    request_id: str,
    body: StudyRequestRespondBody,
    x_study_member_id: str | None = Header(default=None),
    x_study_token: str | None = Header(default=None),
):
    mid, tok = _require_headers(x_study_member_id, x_study_token)
    try:
        return get_store().respond_study_request(
            request_id, mid, tok, action=body.action
        )
    except StudyError as exc:
        _raise_http(exc)


@router.post("/reports")
def create_study_report(
    body: StudyReportBody,
    x_study_member_id: str | None = Header(default=None),
    x_study_token: str | None = Header(default=None),
):
    mid, tok = _require_headers(x_study_member_id, x_study_token)
    try:
        return get_store().report_concern(
            mid,
            tok,
            target_type=body.target_type,
            target_id=body.target_id,
            reason=body.reason,
        )
    except StudyError as exc:
        _raise_http(exc)
