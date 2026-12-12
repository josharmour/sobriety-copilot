"""Stop clearly degenerate model streams without logging generated text."""


class RepetitiveGenerationError(RuntimeError):
    def __init__(self):
        super().__init__("The model returned repetitive output. Please try again shortly.")


def guarded_stream(stream):
    """Bound repetition tracking per channel and always release the upstream stream.

    Require at least 128 characters and 32 copies of a short pattern. This
    catches stuck single-token/short-phrase loops without penalizing ordinary
    repeated words, punctuation, or reasoning/content channel transitions.
    """
    tails = {"content": "", "reasoning": ""}
    try:
        for chunk in stream:
            for choice in chunk.choices or []:
                delta = choice.delta
                fields = {
                    "content": getattr(delta, "content", None),
                    "reasoning": (getattr(delta, "reasoning", None)
                                  or getattr(delta, "reasoning_content", None)),
                }
                for channel, text in fields.items():
                    if not text:
                        continue
                    tail = tails[channel] = (tails[channel] + text)[-1024:]
                    for width in range(1, 33):
                        copies = max(32, (128 + width - 1) // width)
                        size = width * copies
                        if len(tail) >= size:
                            pattern = tail[-width:]
                            if pattern.strip() and tail[-size:] == pattern * copies:
                                raise RepetitiveGenerationError()
            yield chunk
    finally:
        close = getattr(stream, "close", None)
        if close is not None:
            close()
