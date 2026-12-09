from __future__ import annotations

import numpy as np
import librosa

from ..models import AudioSet, ElementFeatures


def extract_features(audio_set: AudioSet, n_fft: int = 2048, hop_length: int = 512,
                     n_mels: int = 64, n_mfcc: int = 20) -> list[ElementFeatures]:
    """Extract descriptive features; no source-separation assumption is made."""
    sr = audio_set.sample_rate
    results = []
    for idx, element_id in enumerate(audio_set.element_ids):
        y = np.asarray(audio_set.audio[:, idx], dtype=np.float32)
        stft = librosa.stft(y, n_fft=n_fft, hop_length=hop_length)
        mag = np.abs(stft).astype(np.float32)
        mean_magnitude = mag.mean(axis=1).astype(np.float32)
        power = mag ** 2
        mel = librosa.feature.melspectrogram(S=power, sr=sr, n_fft=n_fft, n_mels=n_mels)
        log_mel = librosa.power_to_db(mel, ref=np.max).astype(np.float32)
        mfcc = librosa.feature.mfcc(S=log_mel, n_mfcc=n_mfcc).astype(np.float32)
        rms = librosa.feature.rms(y=y, frame_length=n_fft, hop_length=hop_length).reshape(-1).astype(np.float32)
        onset = librosa.onset.onset_strength(y=y, sr=sr, hop_length=hop_length).astype(np.float32)
        harmonic, _ = librosa.effects.hpss(y)
        harm_stft = np.abs(librosa.stft(harmonic, n_fft=n_fft, hop_length=hop_length))
        harmonicity = (np.sum(harm_stft, axis=0) / (np.sum(mag, axis=0) + 1e-8)).astype(np.float32)
        frames = min(rms.size, log_mel.shape[1], mfcc.shape[1], onset.size, harmonicity.size)
        frame_times = librosa.frames_to_time(np.arange(frames), sr=sr, hop_length=hop_length)
        results.append(ElementFeatures(element_id, frame_times, rms[:frames], mean_magnitude,
                                      log_mel[:, :frames], mfcc[:, :frames], harmonicity[:frames], onset[:frames]))
    return results
