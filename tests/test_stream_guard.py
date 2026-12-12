"""Generation failures must stay bounded and must never become visible reasoning."""
from types import SimpleNamespace as NS

import pytest

from src.inference.engine import InferenceEngine
from src.inference.stream_guard import RepetitiveGenerationError, guarded_stream
from src.research.agent import ResearchSession


def chunk(content=None, reasoning=None):
    return NS(choices=[NS(delta=NS(content=content, reasoning_content=reasoning,
                                 tool_calls=None), finish_reason=None)])


class Stream:
    def __init__(self, chunks):
        self.chunks = chunks
        self.closed = False

    def __iter__(self):
        return iter(self.chunks)

    def close(self):
        self.closed = True


@pytest.mark.parametrize('channel', ['content', 'reasoning'])
@pytest.mark.parametrize('pattern', ['x', 'handle', 'lock!!!!'])
def test_repetition_across_chunks_is_stopped_and_closed(channel, pattern):
    stream = Stream([chunk(**{channel: pattern}) for _ in range(200)])
    with pytest.raises(RepetitiveGenerationError, match='repetitive output'):
        list(guarded_stream(stream))
    assert stream.closed


def test_ordinary_prose_and_short_repetitions_are_not_rejected():
    chunks = [chunk(content='A normal sentence. '), chunk(content='-' * 80),
              chunk(reasoning='Repeated word ' * 8), chunk(content='A different conclusion.')]
    stream = Stream(chunks)
    assert list(guarded_stream(stream)) == chunks
    assert stream.closed


def test_channel_boundaries_do_not_create_false_repetition():
    stream = Stream([chunk(content='x' * 80), chunk(reasoning='x' * 80)])
    assert len(list(guarded_stream(stream))) == 2


def test_repetition_in_one_large_chunk_is_stopped():
    stream = Stream([chunk(content='handle' * 100)])
    with pytest.raises(RepetitiveGenerationError):
        list(guarded_stream(stream))
    assert stream.closed


def engine_with_create(create):
    engine = InferenceEngine(api_key='test')
    engine.client = NS(chat=NS(completions=NS(create=create)))
    return engine


def test_generate_never_falls_back_to_reasoning():
    response = NS(choices=[NS(message=NS(content=None, reasoning='private reasoning',
                                        reasoning_content='private reasoning'))])
    engine = engine_with_create(lambda **kw: response)
    assert engine.generate('hello') == ''


def test_engine_stream_uses_guard():
    stream = Stream([chunk(reasoning='x') for _ in range(200)])
    engine = engine_with_create(lambda **kw: stream)
    with pytest.raises(RepetitiveGenerationError):
        list(engine.stream_typed('hello'))
    assert stream.closed


def test_research_stream_uses_guard_even_when_thinking_hidden():
    stream = Stream([chunk(reasoning='x') for _ in range(200)])
    client = NS(chat=NS(completions=NS(create=lambda **kw: stream)))
    session = ResearchSession(client=client, model='test', library=None, extra_body={})
    with pytest.raises(RepetitiveGenerationError):
        list(session._stream_turn([], tools=False))
    assert stream.closed
