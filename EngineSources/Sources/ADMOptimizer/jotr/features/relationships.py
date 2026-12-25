from __future__ import annotations

import numpy as np
from sklearn.metrics.pairwise import cosine_similarity

from ..models import ElementFeatures


def _standardized_envelope(x: np.ndarray) -> np.ndarray:
    x = np.asarray(x, dtype=float)
    return (x - x.mean()) / (x.std() + 1e-8)


def _safe_correlation(a: np.ndarray, b: np.ndarray) -> float:
    if len(a) < 2 or np.std(a) < 1e-10 or np.std(b) < 1e-10:
        return 0.0
    value = float(np.corrcoef(a, b)[0, 1])
    return value if np.isfinite(value) else 0.0


def element_relationship_matrix(features: list[ElementFeatures],
                                audio: np.ndarray | None = None) -> dict[str, object]:
    """Return descriptive pairwise evidence matrices, not a mix model.

    Raw waveform correlation is kept separate from the feature-weighted score:
    it can flag duplicate or strongly related PCM, but cannot establish that two
    ADM tracks share an Object identity.
    """
    n = len(features)
    spectral = np.zeros((n, n), dtype=float)
    activity = np.zeros((n, n), dtype=float)
    onset = np.zeros((n, n), dtype=float)
    waveform = np.zeros((n, n), dtype=float) if audio is not None else None
    if audio is not None:
        audio = np.asarray(audio)
        if audio.ndim != 2 or audio.shape[1] != n:
            raise ValueError(f"audio must be samples x {n} feature elements")
        stride = max(1, int(np.ceil(len(audio) / 200_000)))
        sampled = np.array(audio[::stride], dtype=np.float64, copy=True)
        sampled -= sampled.mean(axis=0, keepdims=True)
        norms = np.linalg.norm(sampled, axis=0)
        waveform[:] = (sampled.T @ sampled) / np.maximum(norms[:, None] * norms[None, :], 1e-15)
        np.clip(waveform, -1.0, 1.0, out=waveform)
        np.fill_diagonal(waveform, 1.0)
    for i in range(n):
        vi = features[i].log_mel.mean(axis=1)
        for j in range(n):
            vj = features[j].log_mel.mean(axis=1)
            spectral[i, j] = cosine_similarity(vi.reshape(1, -1), vj.reshape(1, -1))[0, 0]
            size = min(len(features[i].rms), len(features[j].rms))
            activity[i, j] = _safe_correlation(_standardized_envelope(features[i].rms[:size]),
                                               _standardized_envelope(features[j].rms[:size]))
            size_o = min(len(features[i].onset_strength), len(features[j].onset_strength))
            onset[i, j] = _safe_correlation(_standardized_envelope(features[i].onset_strength[:size_o]),
                                            _standardized_envelope(features[j].onset_strength[:size_o]))
    for m in (spectral, activity, onset):
        np.nan_to_num(m, copy=False, nan=0.0, posinf=0.0, neginf=0.0)
        m[:] = (m + m.T) / 2
        np.fill_diagonal(m, 1.0)
    combined = 0.50 * spectral + 0.30 * activity + 0.20 * onset
    result = {"element_ids": [f.element_id for f in features], "combined": combined,
            "spectral_cosine": spectral, "activity_correlation": activity, "onset_correlation": onset,
            "interpretation": "descriptive similarity only; does not establish shared Object identity or linear mixing"}
    if waveform is not None:
        result["waveform_correlation"] = waveform
        result["waveform_interpretation"] = (
            "sampled Pearson correlation on synchronized PCM; descriptive only, "
            "and never overrides distinct embedded ADM Object IDs"
        )
    return result
