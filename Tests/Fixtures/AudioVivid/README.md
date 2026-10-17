# AVS3 5.1.4 channel identification fixture

`speakers.av3a` contains 47 frames (48128 samples at 48 kHz), encoded at
576 kbit/s with the default MAIN model by the reference encoder at
`zlxyc/Sourcecodeforplayer@e7d244d29454eb04c968cd98a30587303a9c15f8`.
It contains only generated sine tones, without music or third-party recordings.

Generate one second of signed 16-bit little-endian interleaved PCM with amplitude
4000 and frequencies `[200, 300, 400, 60, 600, 700, 800, 900, 1000, 1100]` Hz in
`L,R,C,LFE,Ls,Rs,Ltf,Rtf,Ltr,Rtr` order. Invoke the upstream encoder with:

```
encode -bitdepth 16 -mc MC_5_1_4 576000 48 speakers.pcm speakers.av3a
```

The encoder and its build output are verification tools only, not app dependencies.
The encoder's lookahead/padding produces 48128 output samples from 48000 input samples.
