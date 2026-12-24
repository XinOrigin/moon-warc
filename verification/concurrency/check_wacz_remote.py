#!/usr/bin/env python3
"""Exhaustive interleaving model checker for pipeline/wacz_remote.mbt.

Models the Sans-IO HTTP 206 range session as a small state machine with an
abstract network that may deliver pending range responses in any order, may
duplicate, corrupt, truncate (once, triggering the LFH retry path), or cancel
replay requests.  Explores every reachable interleaving up to the configured
bounds and checks safety invariants on every state and transition.

Run: python3 verification/concurrency/check_wacz_remote.py
"""

from __future__ import annotations

from collections import deque
from dataclasses import dataclass, replace
from typing import Dict, FrozenSet, Iterable, List, Optional, Tuple

TOTAL_SIZE = 16
TAIL_RANGE = (12, 15)
CD_RANGE = (8, 11)
CD_SIZE = 4
REPLAY_RANGE = (6, 7)
REPLAY_LEN = REPLAY_RANGE[1] - REPLAY_RANGE[0] + 1

# (tag, initial range, plain bytes on success, retryable)
MANIFEST_SPECS = (
    ("file:datapackage.json", (0, 1), 2, True),
    ("file:pages/pages.jsonl", (2, 3), 2, False),
    ("file:indexes/index.cdxj", (4, 5), 2, False),
)
RETRY_RANGES = {"file:datapackage.json": (0, 2)}
ALL_TAGS = tuple(spec[0] for spec in MANIFEST_SPECS)
PLAIN_LEN = {spec[0]: spec[2] for spec in MANIFEST_SPECS}
RETRYABLE = frozenset(spec[0] for spec in MANIFEST_SPECS if spec[3])
INITIAL_RANGES = {spec[0]: spec[1] for spec in MANIFEST_SPECS}


def range_len(r: Tuple[int, int]) -> int:
    return r[1] - r[0] + 1


@dataclass(frozen=True)
class Config:
    cd_in_tail: bool = False
    verify_ok: bool = True
    max_cd_bytes: int = 4
    max_manifest_bytes: int = 4
    max_manifest_requests: int = 4
    max_total_index_bytes: int = 8
    max_replay_compressed_bytes: int = 4
    max_replay_uncompressed_bytes: int = 8
    max_http_gzip_bytes: int = 8
    max_replay_attempts: int = 3


@dataclass(frozen=True)
class State:
    phase: str = "AwaitTail"
    failed_reason: Optional[str] = None
    pending_reqs: Tuple[Tuple[str, int, int], ...] = ()
    received: FrozenSet[str] = frozenset()
    retried: FrozenSet[str] = frozenset()
    remaining: int = 0
    planned_request_count: int = 0
    planned_wire_bytes: int = 0
    fetched_wire_bytes: int = 0
    fetched_manifest_bytes: int = 0
    fetched_bytes: int = 0
    request_count: int = 0
    round_trips: int = 0
    manifest_retry_round_counted: bool = False
    pending_replay: Optional[Tuple[str, int, int]] = None
    replay_attempts: int = 0
    replay_done: int = 0
    replay_cancelled: int = 0
    replay_errors: int = 0
    accepted_bytes: int = 0
    accepted_supplies: int = 0


def max_total_manifest(cfg: Config) -> int:
    return cfg.max_manifest_bytes * 4


def fail(state: State, reason: str) -> Tuple[State, str]:
    return replace(state, phase="Failed", failed_reason=reason), reason


def enter_manifests(state: State, cfg: Config) -> Tuple[State, str]:
    total = max_total_manifest(cfg)
    reqs = tuple((tag, r[0], r[1]) for tag, r, _, _ in MANIFEST_SPECS)
    if len(reqs) > cfg.max_manifest_requests:
        return fail(state, "manifest request count exceeds max_manifest_requests")
    for tag, start, end in reqs:
        if range_len((start, end)) > cfg.max_manifest_bytes:
            return fail(state, f"manifest range for {tag} exceeds max_manifest_bytes")
    wire = sum(range_len((s, e)) for _, s, e in reqs)
    if wire > total:
        return fail(state, "cumulative manifest wire bytes exceed total_manifest_bytes")
    plain = sum(PLAIN_LEN[tag] for tag in ALL_TAGS)
    if any(PLAIN_LEN[tag] > cfg.max_total_index_bytes for tag in ALL_TAGS):
        return fail(state, "manifest uncompressed size exceeds max_total_index_bytes")
    if plain > total:
        return fail(state, "cumulative manifest uncompressed bytes exceed total_manifest_bytes")
    return (
        replace(
            state,
            phase="AwaitManifests",
            pending_reqs=reqs,
            remaining=len(reqs),
            planned_request_count=len(reqs),
            planned_wire_bytes=wire,
        ),
        "Ok",
    )


def next_step(state: State) -> Tuple[str, object]:
    if state.phase == "AwaitTail":
        return "NeedRanges", (("tail", TAIL_RANGE[0], TAIL_RANGE[1]),)
    if state.phase == "AwaitCd":
        return "NeedRanges", (("cd", CD_RANGE[0], CD_RANGE[1]),)
    if state.phase == "AwaitManifests":
        batch = tuple(
            (tag, start, end)
            for tag, start, end in state.pending_reqs
            if tag not in state.received
        )
        return "NeedRanges", batch
    if state.phase == "Ready":
        return "IndexReady", None
    return "Failed", state.failed_reason


def find_req(state: State, tag: str) -> Optional[Tuple[str, int, int]]:
    for req in state.pending_reqs:
        if req[0] == tag:
            return req
    return None


def supply_range(
    state: State,
    cfg: Config,
    tag: str,
    start: int,
    length: int,
    outcome: str = "ok",
) -> Tuple[State, str]:
    if state.phase == "Failed":
        return state, state.failed_reason or "failed"
    if state.phase == "Ready":
        return state, "already Ready"
    if state.phase == "AwaitTail":
        if tag != "tail":
            return state, f"expected tail, got {tag}"
        if start != TAIL_RANGE[0]:
            return fail(state, "tail range_start mismatch")
        if length != range_len(TAIL_RANGE):
            return fail(state, "tail range byte length mismatch")
        s = replace(
            state,
            fetched_bytes=state.fetched_bytes + length,
            request_count=state.request_count + 1,
            round_trips=state.round_trips + 1,
            accepted_bytes=state.accepted_bytes + length,
            accepted_supplies=state.accepted_supplies + 1,
        )
        if outcome == "parse_fail":
            return fail(s, "failed to parse remote WACZ ZIP EOCD")
        if CD_SIZE > cfg.max_cd_bytes:
            return fail(s, "ZIP Central Directory size exceeds max_cd_bytes")
        if cfg.cd_in_tail:
            return enter_manifests(s, cfg)
        return replace(s, phase="AwaitCd"), "Ok"
    if state.phase == "AwaitCd":
        if tag != "cd":
            return state, f"expected cd, got {tag}"
        if start != CD_RANGE[0]:
            return fail(state, "Central Directory range_start mismatch")
        if length != range_len(CD_RANGE):
            return fail(state, "Central Directory byte length mismatch")
        s = replace(
            state,
            fetched_bytes=state.fetched_bytes + length,
            request_count=state.request_count + 1,
            round_trips=state.round_trips + 1,
            accepted_bytes=state.accepted_bytes + length,
            accepted_supplies=state.accepted_supplies + 1,
        )
        if outcome == "parse_fail":
            return fail(s, "failed to parse remote WACZ ZIP Central Directory")
        return enter_manifests(s, cfg)
    if state.phase == "AwaitManifests":
        req = find_req(state, tag)
        if req is None:
            return state, f"unexpected range tag in AwaitManifests phase: {tag}"
        if tag in state.received:
            return state, f"duplicate range supplied for tag: {tag}"
        if start != req[1] or length != range_len((req[1], req[2])):
            return fail(state, f"range mismatch for {tag}")
        s = replace(
            state,
            fetched_bytes=state.fetched_bytes + length,
            request_count=state.request_count + 1,
            accepted_bytes=state.accepted_bytes + length,
            accepted_supplies=state.accepted_supplies + 1,
        )
        total = max_total_manifest(cfg)
        if length > total - s.fetched_wire_bytes:
            return fail(s, "cumulative fetched manifest wire bytes exceed limit")
        s = replace(s, fetched_wire_bytes=s.fetched_wire_bytes + length)
        if outcome == "truncated":
            if tag in RETRYABLE and tag not in s.retried:
                retry_range = RETRY_RANGES[tag]
                retry_len = range_len(retry_range)
                if s.planned_request_count >= cfg.max_manifest_requests:
                    return fail(s, "manifest request count with retry exceeds limit")
                if retry_len > cfg.max_manifest_bytes:
                    return fail(s, "LFH retry range exceeds max_manifest_bytes")
                if retry_len > total - s.planned_wire_bytes:
                    return fail(s, "cumulative manifest wire bytes with retry exceed limit")
                new_reqs = tuple(
                    (t, retry_range[0], retry_range[1]) if t == tag else (t, a, b)
                    for t, a, b in s.pending_reqs
                )
                s = replace(
                    s,
                    pending_reqs=new_reqs,
                    retried=s.retried | {tag},
                    planned_request_count=s.planned_request_count + 1,
                    planned_wire_bytes=s.planned_wire_bytes + retry_len,
                )
                if not s.manifest_retry_round_counted:
                    s = replace(
                        s,
                        round_trips=s.round_trips + 1,
                        manifest_retry_round_counted=True,
                    )
                return s, "Ok"
            return fail(s, f"failed extracting remote WACZ entry {tag}: truncated")
        if outcome == "extract_fail":
            return fail(s, f"failed extracting remote WACZ entry {tag}")
        plain_len = PLAIN_LEN[tag]
        if plain_len > total - s.fetched_manifest_bytes:
            return fail(s, "cumulative fetched manifest bytes exceed limit")
        if plain_len > cfg.max_total_index_bytes - s.fetched_manifest_bytes:
            return fail(s, "cumulative fetched manifest bytes exceed max_total_index_bytes")
        s = replace(
            s,
            fetched_manifest_bytes=s.fetched_manifest_bytes + plain_len,
            received=s.received | {tag},
            remaining=s.remaining - 1,
        )
        if s.remaining == 0:
            s = replace(s, round_trips=s.round_trips + 1)
            if not cfg.verify_ok:
                return fail(s, "failed to verify remote WACZ index")
            return replace(s, phase="Ready"), "Ok"
        return s, "Ok"
    raise AssertionError(f"unknown phase {state.phase}")


def request_replay(state: State, cfg: Config) -> Tuple[State, str]:
    if state.phase == "Failed":
        return state, state.failed_reason or "failed"
    if state.phase != "Ready":
        return state, "WACZ remote session index is not ready yet"
    if state.pending_replay is not None:
        return state, "a replay range request is already in flight"
    if state.replay_attempts >= cfg.max_replay_attempts:
        return state, "model replay attempt bound reached"
    if REPLAY_LEN > cfg.max_replay_compressed_bytes:
        return state, "CDXJ replay member length exceeds max_replay_compressed_bytes"
    return (
        replace(
            state,
            pending_replay=("replay", REPLAY_RANGE[0], REPLAY_RANGE[1]),
            replay_attempts=state.replay_attempts + 1,
        ),
        "Ok",
    )


def cancel_replay(state: State) -> State:
    if state.pending_replay is None:
        return state
    return replace(
        state,
        pending_replay=None,
        replay_cancelled=state.replay_cancelled + 1,
    )


def supply_replay(state: State, cfg: Config, length: int) -> Tuple[State, str]:
    if state.pending_replay is None:
        return state, "no pending replay range request"
    pending = state.pending_replay
    s = replace(state, pending_replay=None)
    expected = range_len((pending[1], pending[2]))
    if length != expected:
        return replace(s, replay_errors=s.replay_errors + 1), "replay range byte length mismatch"
    if length > cfg.max_replay_compressed_bytes:
        return replace(s, replay_errors=s.replay_errors + 1), "replay slice exceeds max_replay_compressed_bytes"
    if length > cfg.max_replay_uncompressed_bytes:
        return replace(s, replay_errors=s.replay_errors + 1), "replay slice exceeds max_replay_uncompressed_bytes"
    return (
        replace(
            s,
            fetched_bytes=s.fetched_bytes + length,
            request_count=s.request_count + 1,
            round_trips=s.round_trips + 1,
            accepted_bytes=s.accepted_bytes + length,
            accepted_supplies=s.accepted_supplies + 1,
            replay_done=s.replay_done + 1,
        ),
        "Ok",
    )


def check_state(state: State, cfg: Config) -> None:
    assert state.phase in {"AwaitTail", "AwaitCd", "AwaitManifests", "Ready", "Failed"}
    if state.phase == "Failed":
        assert state.failed_reason is not None
    else:
        assert state.failed_reason is None
    if state.phase == "Ready":
        assert state.remaining == 0
        assert state.received == frozenset(ALL_TAGS)
        assert all(tag in state.received for tag, _, _ in state.pending_reqs)
    if state.phase in {"AwaitTail", "AwaitCd", "AwaitManifests"}:
        assert state.pending_replay is None
    if state.pending_replay is not None:
        assert state.phase == "Ready"
        tag, start, end = state.pending_replay
        assert tag == "replay"
        assert 0 <= start <= end < TOTAL_SIZE
        assert range_len((start, end)) <= cfg.max_replay_compressed_bytes
    total = max_total_manifest(cfg)
    assert 0 <= state.planned_request_count <= cfg.max_manifest_requests
    assert 0 <= state.planned_wire_bytes <= total
    assert 0 <= state.fetched_wire_bytes <= total
    assert 0 <= state.fetched_manifest_bytes <= cfg.max_total_index_bytes
    assert state.fetched_manifest_bytes <= total
    assert state.received <= frozenset(ALL_TAGS)
    assert state.retried <= frozenset(ALL_TAGS)
    if state.phase in {"AwaitManifests", "Ready"}:
        assert state.remaining == len(set(ALL_TAGS) - state.received)
        assert {tag for tag, _, _ in state.pending_reqs} == set(ALL_TAGS)
    elif state.phase in {"AwaitTail", "AwaitCd"}:
        assert state.remaining == 0
    else:
        assert 0 <= state.remaining <= len(ALL_TAGS)
    tags = [tag for tag, _, _ in state.pending_reqs]
    assert len(tags) == len(set(tags)), "duplicate pending manifest tag"
    for tag, start, end in state.pending_reqs:
        assert tag in ALL_TAGS
        assert 0 <= start <= end < TOTAL_SIZE, "pending range out of bounds"
        assert range_len((start, end)) <= cfg.max_manifest_bytes
        if tag in state.retried:
            assert (start, end) == RETRY_RANGES[tag]
    assert state.fetched_bytes == state.accepted_bytes
    assert state.request_count == state.accepted_supplies
    assert state.replay_done + state.replay_cancelled + state.replay_errors <= state.replay_attempts
    assert state.replay_done <= state.replay_attempts
    assert state.replay_cancelled <= state.replay_attempts
    assert state.replay_errors <= state.replay_attempts
    for value in (
        state.fetched_bytes,
        state.request_count,
        state.round_trips,
        state.planned_request_count,
        state.planned_wire_bytes,
        state.fetched_wire_bytes,
        state.fetched_manifest_bytes,
        state.replay_attempts,
        state.replay_done,
        state.replay_cancelled,
        state.replay_errors,
    ):
        assert value >= 0


def check_next_step(state: State, cfg: Config) -> None:
    kind, payload = next_step(state)
    if kind == "NeedRanges":
        assert state.phase in {"AwaitTail", "AwaitCd", "AwaitManifests"}
        batch = payload
        assert isinstance(batch, tuple) and len(batch) > 0, "empty NeedRanges batch"
        tags = [tag for tag, _, _ in batch]
        assert len(tags) == len(set(tags)), "duplicate tag in NeedRanges batch"
        for tag, start, end in batch:
            assert 0 <= start <= end < TOTAL_SIZE, "emitted range out of bounds"
            if state.phase == "AwaitTail":
                assert tag == "tail" and (start, end) == TAIL_RANGE
            elif state.phase == "AwaitCd":
                assert tag == "cd" and (start, end) == CD_RANGE
            else:
                assert tag in ALL_TAGS and tag not in state.received
                req = find_req(state, tag)
                assert req is not None and (start, end) == (req[1], req[2])
        if state.phase == "AwaitManifests":
            expected = [
                tag for tag, _, _ in state.pending_reqs if tag not in state.received
            ]
            assert tags == expected, "NeedRanges batch does not match pending tags"
    elif kind == "IndexReady":
        assert state.phase == "Ready"
    else:
        assert state.phase == "Failed"
        assert payload == state.failed_reason


def explore(cfg: Config) -> Dict[str, object]:
    start = State()
    queue = deque([start])
    visited = {start: 0}
    transitions = 0
    max_depth = 0
    while queue:
        state = queue.popleft()
        depth = visited[state]
        max_depth = max(max_depth, depth)
        check_state(state, cfg)
        check_next_step(state, cfg)

        # Probes: rejected calls must not mutate state.
        probes = [("bogus", 0, 1, "ok")]
        if state.phase == "Ready":
            probes.append(("tail", TAIL_RANGE[0], range_len(TAIL_RANGE), "ok"))
        if state.phase == "Failed":
            probes.append(("tail", TAIL_RANGE[0], range_len(TAIL_RANGE), "ok"))
        if state.phase == "AwaitTail":
            probes.append(("cd", CD_RANGE[0], range_len(CD_RANGE), "ok"))
        if state.phase == "AwaitCd":
            probes.append(("tail", TAIL_RANGE[0], range_len(TAIL_RANGE), "ok"))
        if state.phase == "AwaitManifests":
            probes.append(("tail", TAIL_RANGE[0], range_len(TAIL_RANGE), "ok"))
            for tag in state.received:
                req = find_req(state, tag)
                assert req is not None
                probes.append((tag, req[1], range_len((req[1], req[2])), "ok"))
        for tag, start_pos, length, outcome in probes:
            new_state, result = supply_range(state, cfg, tag, start_pos, length, outcome)
            assert result != "Ok", f"probe unexpectedly accepted: {tag}"
            assert new_state == state, f"rejected supply mutated state: {tag}"
        if state.pending_replay is None:
            new_state, result = supply_replay(state, cfg, REPLAY_LEN)
            assert result != "Ok" and new_state == state
            assert cancel_replay(state) == state
        if state.phase != "Ready":
            new_state, result = request_replay(state, cfg)
            assert result != "Ok" and new_state == state
        if state.pending_replay is not None:
            new_state, result = request_replay(state, cfg)
            assert result != "Ok" and new_state == state
        if (
            state.phase == "Ready"
            and state.pending_replay is None
            and state.replay_attempts >= cfg.max_replay_attempts
        ):
            new_state, result = request_replay(state, cfg)
            assert result != "Ok" and new_state == state

        next_states: List[State] = []
        if state.phase == "AwaitTail":
            tail_len = range_len(TAIL_RANGE)
            for outcome in ("ok", "parse_fail"):
                next_states.append(
                    supply_range(state, cfg, "tail", TAIL_RANGE[0], tail_len, outcome)[0]
                )
            next_states.append(
                supply_range(state, cfg, "tail", TAIL_RANGE[0] + 1, tail_len)[0]
            )
            next_states.append(
                supply_range(state, cfg, "tail", TAIL_RANGE[0], tail_len - 1)[0]
            )
            next_states.append(
                supply_range(state, cfg, "tail", TAIL_RANGE[0], tail_len + 1)[0]
            )
        elif state.phase == "AwaitCd":
            cd_len = range_len(CD_RANGE)
            for outcome in ("ok", "parse_fail"):
                next_states.append(
                    supply_range(state, cfg, "cd", CD_RANGE[0], cd_len, outcome)[0]
                )
            next_states.append(
                supply_range(state, cfg, "cd", CD_RANGE[0] + 1, cd_len)[0]
            )
            next_states.append(
                supply_range(state, cfg, "cd", CD_RANGE[0], cd_len - 1)[0]
            )
            next_states.append(
                supply_range(state, cfg, "cd", CD_RANGE[0], cd_len + 1)[0]
            )
        elif state.phase == "AwaitManifests":
            for tag, start_pos, end_pos in state.pending_reqs:
                if tag in state.received:
                    continue
                length = range_len((start_pos, end_pos))
                for outcome in ("ok", "truncated", "extract_fail"):
                    next_states.append(
                        supply_range(state, cfg, tag, start_pos, length, outcome)[0]
                    )
                next_states.append(
                    supply_range(state, cfg, tag, start_pos + 1, length)[0]
                )
                next_states.append(
                    supply_range(state, cfg, tag, start_pos, length - 1)[0]
                )
                next_states.append(
                    supply_range(state, cfg, tag, start_pos, length + 1)[0]
                )
                if tag in state.retried:
                    orig = INITIAL_RANGES[tag]
                    if (orig[0], orig[1]) != (start_pos, end_pos):
                        next_states.append(
                            supply_range(
                                state,
                                cfg,
                                tag,
                                orig[0],
                                range_len(orig),
                                "ok",
                            )[0]
                        )
        elif state.phase == "Ready":
            if state.pending_replay is None and state.replay_attempts < cfg.max_replay_attempts:
                next_states.append(request_replay(state, cfg)[0])
            if state.pending_replay is not None:
                next_states.append(cancel_replay(state))
                next_states.append(supply_replay(state, cfg, REPLAY_LEN)[0])
                next_states.append(supply_replay(state, cfg, REPLAY_LEN + 1)[0])
                over = cfg.max_replay_compressed_bytes + 1
                if over == REPLAY_LEN:
                    over += 1
                next_states.append(supply_replay(state, cfg, over)[0])

        for new_state in next_states:
            if new_state == state:
                continue
            transitions += 1
            if new_state not in visited:
                visited[new_state] = depth + 1
                queue.append(new_state)

    ready_states = [s for s in visited if s.phase == "Ready"]
    return {
        "states": len(visited),
        "transitions": transitions,
        "max_depth": max_depth,
        "ready_reachable": bool(ready_states),
        "failed_reachable": any(s.phase == "Failed" for s in visited),
        "replay_done_reachable": any(s.replay_done > 0 for s in visited),
        "replay_cancel_reachable": any(s.replay_cancelled > 0 for s in visited),
        "retry_reachable": any(s.retried for s in visited),
        "max_fetched_bytes": max(s.fetched_bytes for s in visited),
        "max_request_count": max(s.request_count for s in visited),
        "max_round_trips": max(s.round_trips for s in visited),
    }


def simulate_fair(cfg: Config, order: Iterable[str], retry_first: bool) -> State:
    state = State()
    order = list(order)
    assert sorted(order) == sorted(ALL_TAGS)
    for _ in range(64):
        kind, payload = next_step(state)
        if kind == "IndexReady":
            return state
        assert kind == "NeedRanges", f"fair run failed: {payload}"
        batch = list(payload)
        assert batch
        batch.sort(key=lambda req: order.index(req[0]) if req[0] in order else -1)
        deferred = []
        for tag, start, end in batch:
            length = range_len((start, end))
            if tag in ("tail", "cd"):
                state, result = supply_range(state, cfg, tag, start, length, "ok")
                assert result == "Ok", result
            elif tag in RETRYABLE and tag not in state.retried:
                if retry_first:
                    state, result = supply_range(state, cfg, tag, start, length, "truncated")
                    assert result == "Ok", result
                else:
                    deferred.append((tag, start, end))
            else:
                state, result = supply_range(state, cfg, tag, start, length, "ok")
                assert result == "Ok", result
        for tag, start, end in deferred:
            state, result = supply_range(
                state, cfg, tag, start, range_len((start, end)), "truncated"
            )
            assert result == "Ok", result
    raise AssertionError("fair run did not reach IndexReady within 64 steps")


def check_fair_runs() -> int:
    runs = 0
    for cd_in_tail in (False, True):
        cfg = Config(cd_in_tail=cd_in_tail)
        for order in (
            ("file:datapackage.json", "file:pages/pages.jsonl", "file:indexes/index.cdxj"),
            ("file:indexes/index.cdxj", "file:pages/pages.jsonl", "file:datapackage.json"),
            ("file:pages/pages.jsonl", "file:datapackage.json", "file:indexes/index.cdxj"),
        ):
            for retry_first in (True, False):
                state = simulate_fair(cfg, order, retry_first)
                check_state(state, cfg)
                assert state.phase == "Ready"
                assert state.received == frozenset(ALL_TAGS)
                assert state.remaining == 0
                assert state.retried == frozenset({"file:datapackage.json"})
                assert state.replay_done == 0
                # Replay after Ready must succeed once and then reject duplicates.
                state2, result = request_replay(state, cfg)
                assert result == "Ok"
                state3, result = supply_replay(state2, cfg, REPLAY_LEN)
                assert result == "Ok"
                assert state3.replay_done == 1
                state4, result = supply_replay(state3, cfg, REPLAY_LEN)
                assert result != "Ok" and state4 == state3
                # Cancel path: request, cancel, supply must be rejected, re-request works.
                state5, result = request_replay(state3, cfg)
                assert result == "Ok"
                state6 = cancel_replay(state5)
                assert state6.pending_replay is None
                state7, result = supply_replay(state6, cfg, REPLAY_LEN)
                assert result != "Ok" and state7 == state6
                state8, result = request_replay(state6, cfg)
                assert result == "Ok"
                state9, result = supply_replay(state8, cfg, REPLAY_LEN)
                assert result == "Ok"
                assert state9.replay_done == 2
                runs += 1
    return runs


def check_abandonment() -> int:
    """No hidden timeout/abandon transition: a pending batch stays pending and
    next_step is idempotent until the caller supplies or cancels (cancel only
    applies to replay)."""
    cfg = Config()
    state = State()
    checks = 0
    for _ in range(3):
        kind, payload = next_step(state)
        assert kind == "NeedRanges" and payload
        again_kind, again_payload = next_step(state)
        assert (again_kind, again_payload) == (kind, payload)
        checks += 1
        if state.phase == "AwaitTail":
            state, result = supply_range(state, cfg, "tail", TAIL_RANGE[0], range_len(TAIL_RANGE), "ok")
            assert result == "Ok"
        elif state.phase == "AwaitCd":
            state, result = supply_range(state, cfg, "cd", CD_RANGE[0], range_len(CD_RANGE), "ok")
            assert result == "Ok"
        else:
            break
    assert state.phase == "AwaitManifests"
    batch = next_step(state)[1]
    assert len(batch) == len(ALL_TAGS)
    for _ in range(5):
        assert next_step(state) == ("NeedRanges", batch)
        assert cancel_replay(state) == state
        checks += 1
    # Abandoning one pending tag keeps it in every subsequent batch.
    tag, start, end = batch[0]
    state2, result = supply_range(state, cfg, tag, start, range_len((start, end)), "ok")
    assert result == "Ok"
    remaining_batch = next_step(state2)[1]
    assert tag not in [t for t, _, _ in remaining_batch]
    assert len(remaining_batch) == len(ALL_TAGS) - 1
    for _ in range(5):
        assert next_step(state2) == ("NeedRanges", remaining_batch)
        checks += 1
    return checks


def run() -> Dict[str, object]:
    configs = [
        ("default-cd-after-tail", Config(), True, True),
        ("cd-in-tail", Config(cd_in_tail=True), True, True),
        ("verify-fails", Config(verify_ok=False), False, True),
        ("retry-request-limit", Config(max_manifest_requests=3), True, True),
        ("retry-range-limit", Config(max_manifest_bytes=2), True, True),
        ("index-bytes-limit", Config(max_total_index_bytes=5), False, True),
        ("cd-bytes-limit", Config(max_cd_bytes=3), False, True),
        ("replay-compressed-limit", Config(max_replay_compressed_bytes=1), True, True),
    ]
    results = {}
    for name, cfg, expect_ready, expect_failed in configs:
        stats = explore(cfg)
        assert stats["ready_reachable"] == expect_ready, (name, stats)
        assert stats["failed_reachable"] == expect_failed, (name, stats)
        results[name] = stats
    fair_runs = check_fair_runs()
    abandonment_checks = check_abandonment()
    return {
        "configs": results,
        "fair_runs": fair_runs,
        "abandonment_checks": abandonment_checks,
    }


def main() -> int:
    result = run()
    total_states = sum(int(v["states"]) for v in result["configs"].values())
    total_transitions = sum(int(v["transitions"]) for v in result["configs"].values())
    print("wacz_remote_session model check: PASS")
    for name, stats in result["configs"].items():
        print(
            f"  {name}: states={stats['states']} transitions={stats['transitions']} "
            f"depth={stats['max_depth']} ready={stats['ready_reachable']} "
            f"failed={stats['failed_reachable']} retry={stats['retry_reachable']} "
            f"replay_done={stats['replay_done_reachable']} "
            f"replay_cancel={stats['replay_cancel_reachable']}"
        )
    print(f"  fair delivery runs: {result['fair_runs']}")
    print(f"  abandonment/idempotence checks: {result['abandonment_checks']}")
    print(f"  total states={total_states} transitions={total_transitions}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
