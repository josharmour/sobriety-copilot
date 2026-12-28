"""Image attachment handling across nginx, /api/chat, /api/research, and ResearchSession."""

import asyncio
import json
import os
import re
from types import SimpleNamespace

import pytest

from src.research.agent import ResearchSession
from src.research.library import Library

REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
DOCS = os.path.join(REPO_ROOT, "documents")
SAMPLE_IMAGE = "data:image/jpeg;base64,/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAA=="


def _delta(content=None):
    return SimpleNamespace(
        choices=[
            SimpleNamespace(
                delta=SimpleNamespace(content=content, tool_calls=None, reasoning=None),
                finish_reason=None,
            )
        ]
    )


class _FakeLLM:
    def __init__(self, turns):
        self.turns = list(turns)
        self.requests = []
        self.chat = SimpleNamespace(completions=SimpleNamespace(create=self.create))

    def create(self, **kw):
        self.requests.append(kw)
        return iter(self.turns.pop(0))


def _fake_request():
    return SimpleNamespace(headers={}, client=SimpleNamespace(host="127.0.0.1"))


def _load_server():
    fastapi = pytest.importorskip("fastapi")
    os.environ.setdefault("LLM_API_KEY", "test")
    from src import server
    return server, fastapi.HTTPException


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


def test_nginx_api_allows_photo_payloads():
    conf_path = os.path.join(REPO_ROOT, "nginx", "conf.d", "default.conf")
    conf = open(conf_path, encoding="utf-8").read()
    m = re.search(r"location /api/\s*\{([^}]*)\}", conf, re.DOTALL)
    assert m is not None
    size_match = re.search(r"client_max_body_size\s+(\d+)([mMkK]?);", m.group(1))
    assert size_match is not None, "location /api/ must raise client_max_body_size above nginx's 1m default"
    val = int(size_match.group(1))
    unit = size_match.group(2).lower()
    size_mb = val if unit == "m" else (val / 1024 if unit == "k" else val / (1024 * 1024))
    assert size_mb >= 10


@pytest.mark.skipif(
    not os.path.isfile(os.path.join(DOCS, ".manifests", "alcoholics-anonymous.json")),
    reason="manifests not present",
)
def test_research_session_sends_multimodal_user_content_and_skips_prefetch():
    lib = Library(DOCS)
    llm = _FakeLLM([[_delta(content="That is page 221 of As Bill Sees It.")]])
    prefetch_called = False

    class _ExplodingRetriever:
        def retrieve(self, *args, **kwargs):
            nonlocal prefetch_called
            prefetch_called = True
            return []

    session = ResearchSession(
        client=llm,
        model="dsv41",
        library=lib,
        extra_body={},
        retriever=_ExplodingRetriever(),
    )
    prompt = "The person shared a photo without a caption."
    events = [
        e
        for e in session.run(
            prompt,
            [],
            "SYSTEM",
            images=[SAMPLE_IMAGE],
            prefetch=False,
        )
        if e is not None
    ]
    assert not prefetch_called
    assert any("page 221" in e.get("token", "") for e in events)
    user_msg = llm.requests[0]["messages"][-1]
    assert user_msg["role"] == "user"
    assert isinstance(user_msg["content"], list)
    assert user_msg["content"][0] == {"type": "text", "text": prompt}
    assert user_msg["content"][1] == {"type": "image_url", "image_url": {"url": SAMPLE_IMAGE}}


def test_extract_valid_images_filters_and_caps():
    server, _ = _load_server()
    payload = server.ChatRequest(
        message="",
        images=[
            "https://example.com/not-a-data-url.jpg",
            "data:text/plain;base64,abc",
            f"{SAMPLE_IMAGE}1",
            f"{SAMPLE_IMAGE}2",
            f"{SAMPLE_IMAGE}3",
            f"{SAMPLE_IMAGE}4",
            f"{SAMPLE_IMAGE}5",
        ],
    )
    valid = server._extract_valid_images(payload)
    # Sliced to first 4 entries, then filtered to data:image/
    assert valid == [f"{SAMPLE_IMAGE}1", f"{SAMPLE_IMAGE}2"]


def test_empty_message_without_images_is_rejected():
    server, HTTPException = _load_server()
    req = _fake_request()
    with pytest.raises(HTTPException) as exc:
        server._classic_chat(server.ChatRequest(message="   "), req)
    assert exc.value.status_code == 400
    with pytest.raises(HTTPException) as exc2:
        server.research(server.ChatRequest(message="   "), req)
    assert exc2.value.status_code == 400


def test_image_only_rejected_when_vision_disabled(monkeypatch):
    server, HTTPException = _load_server()
    monkeypatch.setattr(server, "LLM_SUPPORTS_IMAGES", False)
    req = _fake_request()
    payload = server.ChatRequest(message="", images=[SAMPLE_IMAGE])
    with pytest.raises(HTTPException) as exc:
        server._classic_chat(payload, req)
    assert exc.value.status_code == 400
    assert "not enabled" in exc.value.detail.lower()
    with pytest.raises(HTTPException) as exc2:
        server.research(payload, req)
    assert exc2.value.status_code == 400
    assert "not enabled" in exc2.value.detail.lower()


def test_research_endpoint_accepts_image_only_and_forwards_images(monkeypatch):
    server, _ = _load_server()
    captured = {}

    class _FakeSession:
        answer_kind = "reply"
        steps = 0
        words_read = 0

        def __init__(self, **kwargs):
            pass

        def run(self, query, history, sys_msg, images=None, prefetch=True):
            captured["query"] = query
            captured["images"] = images
            captured["prefetch"] = prefetch
            yield {"token": "I see page 221."}

    monkeypatch.setattr(server, "LLM_SUPPORTS_IMAGES", True)
    monkeypatch.setattr(server, "ResearchSession", _FakeSession)
    monkeypatch.setattr(server, "_get_research_library", lambda: object())
    monkeypatch.setattr(server, "_get_retriever", lambda: None)
    monkeypatch.setattr(server, "_record_chat_user", lambda p, r: None)
    monkeypatch.setattr(server, "_generate_followups", lambda q, a: [])
    monkeypatch.setattr(server, "format_state_note", lambda st: "")
    monkeypatch.setattr(server.memory_manager, "get_user_state", lambda uid: None)
    monkeypatch.setattr(server.memory_manager, "touch", lambda uid: None)

    resp = server.research(server.ChatRequest(message="", images=[SAMPLE_IMAGE]), _fake_request())
    events = _drain_stream(resp)
    assert any(e.get("token") == "I see page 221." for e in events)
    assert captured["query"] == server._DEFAULT_IMAGE_QUERY
    assert captured["images"] == [SAMPLE_IMAGE]
    assert captured["prefetch"] is False


def test_classic_chat_accepts_image_only_without_false_no_context(monkeypatch):
    server, _ = _load_server()
    captured = {}

    class _FakeEngine:
        model = "dsv41"

        def stream_typed(
            self,
            prompt,
            history=None,
            system_message=None,
            continue_text=None,
            n_blocks=1,
            user_content=None,
        ):
            captured["prompt"] = prompt
            captured["user_content"] = user_content
            yield ("token", "Looks like As Bill Sees It, p. 221.")
            yield ("finish", "stop")

    class _FailIfCalledRetriever:
        def retrieve(self, *args, **kwargs):
            raise AssertionError("retrieve should be skipped for caption-less photo messages")

    monkeypatch.setattr(server, "LLM_SUPPORTS_IMAGES", True)
    monkeypatch.setattr(server, "engine", _FakeEngine())
    monkeypatch.setattr(server, "engine_fallback", None)
    monkeypatch.setattr(server, "_safe_get_retriever", lambda: _FailIfCalledRetriever())
    monkeypatch.setattr(server, "_generate_followups", lambda q, a: [])
    monkeypatch.setattr(server, "format_state_note", lambda st: "")
    monkeypatch.setattr(server.memory_manager, "get_user_state", lambda uid: None)
    monkeypatch.setattr(server.memory_manager, "touch", lambda uid: None)

    resp = server._classic_chat(server.ChatRequest(message="", images=[SAMPLE_IMAGE]), _fake_request())
    events = _drain_stream(resp)
    assert any("221" in e.get("token", "") for e in events)
    assert "No recovery literature has been indexed yet" not in captured["prompt"]
    assert captured["user_content"] == [
        {"type": "text", "text": server._DEFAULT_IMAGE_QUERY},
        {"type": "image_url", "image_url": {"url": SAMPLE_IMAGE}},
    ]
