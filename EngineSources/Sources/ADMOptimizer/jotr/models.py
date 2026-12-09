from __future__ import annotations

from dataclasses import asdict, dataclass, field
from typing import Any

import numpy as np


@dataclass
class AudioSet:
    audio: np.ndarray  # samples x elements, float32
    sample_rate: int
    element_ids: list[str]
    source_paths: list[str]
    bit_depths: list[int | None] = field(default_factory=list)
    channel_layout: str | None = None
    source_channel_count: int = 0
    selected_track_indices: list[int] = field(default_factory=list)
    sync_report: dict[str, Any] = field(default_factory=dict)


@dataclass
class ElementFeatures:
    element_id: str
    frame_times: np.ndarray
    rms: np.ndarray
    stft_mean_magnitude: np.ndarray
    log_mel: np.ndarray
    mfcc: np.ndarray
    harmonicity: np.ndarray
    onset_strength: np.ndarray
    metadata: dict[str, Any] = field(default_factory=dict)


@dataclass
class InferredObjectProfile:
    stable_object_id: str
    status: str = "inferred"
    confidence: float = 0.0
    evidence: list[str] = field(default_factory=list)
    candidate_element_ids: list[str] = field(default_factory=list)
    spatial_summary: dict[str, Any] = field(default_factory=dict)
    audio_summary: dict[str, Any] = field(default_factory=dict)
    metadata_hints: dict[str, Any] = field(default_factory=dict)


def jsonable(value: Any) -> Any:
    if isinstance(value, np.ndarray):
        return value.tolist()
    if isinstance(value, np.generic):
        return value.item()
    if hasattr(value, "__dataclass_fields__"):
        return {k: jsonable(v) for k, v in asdict(value).items()}
    if isinstance(value, dict):
        return {str(k): jsonable(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return [jsonable(v) for v in value]
    return value
