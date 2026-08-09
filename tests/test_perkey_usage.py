"""Per-key USAGE capture: the menu-bar BY KEY rows need a real per-key
request/token tally, and Anthropic OAuth/bearer callers (Claude Code) must
fingerprint just like raw-SDK x-api-key callers."""
from __future__ import annotations

from multidict import CIMultiDict

from proxy.keys import fingerprint
from state.manager import record_usage, load_state


def test_anthropic_fingerprints_bearer_not_just_x_api_key():
    # OAuth / Claude Code path: no x-api-key, only Authorization: Bearer.
    h = CIMultiDict({"Authorization": "Bearer sk-ant-oat-AAAA-wxyz"})
    fp = fingerprint("anthropic", h, "")
    assert fp is not None, "bearer-auth anthropic call must still fingerprint"
    _, tail = fp
    assert tail == "wxyz"

    # x-api-key still wins when present (SDK path), unchanged behaviour.
    h2 = CIMultiDict({"x-api-key": "sk-ant-api-1234"})
    fp2 = fingerprint("anthropic", h2, "")
    assert fp2 is not None and fp2[1] == "1234"


def test_record_usage_tallies_requests_and_tokens_per_key():
    # Two calls on the same key fingerprint accumulate requests + tokens.
    record_usage("anthropic", "claude-opus-4-8", 100, 50,
                 key_fp="fp-aaaa", key_tail="wxyz")
    record_usage("anthropic", "claude-opus-4-8", 200, 25,
                 key_fp="fp-aaaa", key_tail="wxyz")

    st = load_state()
    bk = st["by_key"]["fp-aaaa"]
    assert bk["tail"] == "wxyz"
    assert bk["provider"] == "anthropic"
    assert bk["requests"] == 2
    assert bk["input_tokens"] == 300
    assert bk["output_tokens"] == 75


def test_mtd_accumulates_metered_value_per_provider():
    # The subscription break-even shadow value: month-to-date metered USD per
    # provider, accumulated regardless of how the call is actually billed.
    record_usage("anthropic", "claude-opus-4-8", 1_000_000, 0)
    record_usage("anthropic", "claude-opus-4-8", 1_000_000, 0)
    st = load_state()
    mtd = st["mtd"]
    # MTD tracks by_provider in lockstep (both accumulate the same priced cost),
    # and the second call doubled the first — price-agnostic assertions.
    assert mtd["by_provider"]["anthropic"] == st["by_provider"]["anthropic"]
    assert mtd["by_provider"]["anthropic"] > 0
    assert "month" in mtd and "since" in mtd
