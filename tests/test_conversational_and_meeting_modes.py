"""Tests for Phase 1 (conversational core + distill hygiene) and Phase 2 (meeting/chair modes)."""

import asyncio
import json
import os
from types import SimpleNamespace

import pytest

from src.prompts.templates import TONE_VARIANTS, mode_instructions_for, system_message_for_tone
from src.research.agent import (
    ResearchSession,
    _ANSWER_INSTRUCTIONS_CHAIR,
    _ANSWER_INSTRUCTIONS_MEETING,
)
from src.research.library import Library

REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
DOCS = os.path.join(REPO_ROOT, "documents")


def _load_server():
    pytest.importorskip("fastapi")
    os.environ.setdefault("LLM_API_KEY", "test")
    from src import server
    return server


def _fake_request():
    return SimpleNamespace(headers={}, client=SimpleNamespace(host="127.0.0.1"))


def _drain_stream(response) -> list[dict]:
    async def _collect():
        events = []
        async for chunk in response.body_iterator:
            text = chunk.decode("utf-8") if isinstance(chunk, bytes) else chunk
            for line in text.splitlines():
                if not line.startswith("data:"):
                    continue
                raw = line[len("data:"):].strip()
                if raw and raw != "[DONE]":
                    events.append(json.loads(raw))
        return events

    return asyncio.run(_collect())


def test_tones_and_mode_instructions():
    assert {"warm", "balanced", "reflective", "factual", "brief"}.issubset(TONE_VARIANTS)
    warm = system_message_for_tone("warm")
    assert "one specific, grounded question" in warm
    assert "Do NOT tack a boilerplate" in warm

    meeting = mode_instructions_for("meeting")
    assert "Heart of it" in meeting
    assert "Reflection sparks" in meeting
    assert "already at one" in meeting

    chair = mode_instructions_for("chair")
    assert "Readings to open with" in chair
    assert "Discussion questions" in chair

    assert mode_instructions_for(None) == ""
    assert mode_instructions_for("chat") == ""


@pytest.mark.skipif(
    not os.path.isfile(os.path.join(DOCS, ".manifests", "alcoholics-anonymous.json")),
    reason="manifests not present",
)
def test_research_session_answer_styles_for_meeting_and_chair():
    lib = Library(DOCS)
    s_meeting = ResearchSession(client=None, model="m", library=lib, extra_body={}, answer_style="meeting")
    assert s_meeting._instructions("reply") == _ANSWER_INSTRUCTIONS_MEETING
    assert s_meeting._instructions("research") == _ANSWER_INSTRUCTIONS_MEETING

    s_chair = ResearchSession(client=None, model="m", library=lib, extra_body={}, answer_style="chair")
    assert s_chair._instructions("reply") == _ANSWER_INSTRUCTIONS_CHAIR


def test_distill_parser_filters_question_facts_and_extracts_superseded():
    server = _load_server()
    raw = json.dumps({
        "new_facts": [
            "tell me about the two ideas in the first step",
            "What does the Big Book say about fear?",
            "Has a sponsor",
            "How do I work Step 4",
            "Prefers Tuesday evening Big Book meetings",
        ],
        "superseded_facts": ["Actively seeking a first sponsor"],
        "threads": [],
    })
    parsed = server._parse_distill_response(raw)
    assert parsed["new_facts"] == [
        "Has a sponsor",
        "Prefers Tuesday evening Big Book meetings",
    ]
    assert parsed["superseded_facts"] == ["Actively seeking a first sponsor"]


def test_research_endpoint_forces_agent_for_meeting_mode_even_on_short_topic(monkeypatch):
    server = _load_server()
    captured = {}

    class _FakeSession:
        answer_kind = "research"
        steps = 1
        words_read = 200

        def __init__(self, **kwargs):
            captured["answer_style"] = kwargs.get("answer_style")

        def run(self, query, history, sys_msg, images=None, prefetch=True):
            captured["query"] = query
            captured["sys_msg"] = sys_msg
            yield {"token": "**Heart of it** Acceptance means facing life on life's terms."}

    monkeypatch.setattr(server, "CHAT_ROUTER", "auto")
    monkeypatch.setattr(server, "ResearchSession", _FakeSession)
    monkeypatch.setattr(server, "_get_research_library", lambda: object())
    monkeypatch.setattr(server, "_get_retriever", lambda: None)
    monkeypatch.setattr(server, "_record_chat_user", lambda p, r: None)
    monkeypatch.setattr(server, "format_state_note", lambda st: "")
    monkeypatch.setattr(server.memory_manager, "get_user_state", lambda uid: None)
    monkeypatch.setattr(server.memory_manager, "touch", lambda uid: None)

    def _fake_followups(q, a, mode=None):
        captured["followup_mode"] = mode
        return ["Compare Big Book vs 12&12 on acceptance"]

    monkeypatch.setattr(server, "_generate_followups", _fake_followups)

    # Short 1-word topic ("Acceptance") would normally bounce to _classic_chat
    # under CHAT_ROUTER=auto, but mode="meeting" forces ResearchSession.
    resp = server.research(
        server.ChatRequest(message="Acceptance", mode="meeting"),
        _fake_request(),
    )
    events = _drain_stream(resp)
    assert captured["answer_style"] == "meeting"
    assert captured["followup_mode"] == "meeting"
    assert "At a Meeting" in captured["sys_msg"]
    assert any("Heart of it" in e.get("token", "") for e in events)
