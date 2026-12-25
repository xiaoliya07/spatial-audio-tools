#include "Binaural.h"
#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <vector>
using namespace std;
struct BRRing {
  atomic<unsigned> read{0}, write{0};
  float data[16384][2];
};
static_assert(ATOMIC_INT_LOCK_FREE == 2, "Requires lock-free counters");
BRRing *brCreate() { return new BRRing; }
void brFree(BRRing *r) { delete r; }
int brCount(BRRing *r) {
  unsigned w = r->write.load();
  return int(w - r->read.load());
}
void brPush(BRRing *r, const float *p, int n) {
  unsigned w = r->write.load();
  for (int i = 0; i < n; i++)
    memcpy(r->data[(w + i) & 16383], p + 2 * i, 8);
  r->write.store(w + n);
}
static int pullFrames(BRRing *r, float *l, float *right, int n) {
  unsigned a = r->read.load();
  int k = min(n, int(r->write.load() - a));
  for (int i = 0; i < k; i++) {
    auto p = r->data[(a + i) & 16383];
    l[i] = p[0];
    right[i] = p[1];
  }
  fill(l + k, l + n, 0);
  fill(right + k, right + n, 0);
  r->read.store(a + k);
  return k;
}
void brPull(BRRing *r, float *l, float *right, int n) {
  pullFrames(r,l,right,n);
}
namespace {
constexpr unsigned captureSize = 262144;
struct MonitorCapture {
  atomic<unsigned> read{0}, write{0};
  atomic<int> rate{0}, error{0};
  atomic<bool> recording{false};
  atomic_flag producer = ATOMIC_FLAG_INIT;
  float pcm[2][captureSize]{};
} capture;
}
// Begin/end and draining are serialized on the file writer. Only that
// thread can wait for the last callback to finish.
void brCaptureEnd() {
  capture.recording.store(false);
  while (capture.producer.test_and_set()) {}
  capture.producer.clear();
}
void brCaptureBegin() {
  brCaptureEnd();
  capture.read = capture.write = 0;
  capture.rate = capture.error = 0;
  capture.recording = true;
}
int brCaptureError() { return capture.error.load(); }
void brMonitorPull(BRRing *r, float *l, float *right, int n, int rate) {
  int count = pullFrames(r,l,right,n);
  if (!count || !capture.recording.load()) return;
  if (capture.producer.test_and_set()) {
    if (capture.recording.load()) capture.error = 3;
    return;
  }
  if (capture.recording.load() && !capture.error.load()) {
    if (!capture.rate.load()) capture.rate = rate;
    unsigned w = capture.write.load();
    if (capture.rate.load() != rate) capture.error = 2;
    else if (w - capture.read.load() + unsigned(count) > captureSize) capture.error = 1;
    else {
      for (int i=0; i<count; ++i) {
        unsigned j = (w+i) & (captureSize-1);
        capture.pcm[0][j] = l[i];
        capture.pcm[1][j] = right[i];
      }
      capture.write.store(w+count);
    }
  }
  capture.producer.clear();
}
int brCaptureRead(float *l, float *right, int n, int *rate) {
  unsigned a = capture.read.load();
  int count = min(n,int(capture.write.load()-a));
  *rate = capture.rate.load();
  for (int i=0; i<count; ++i) {
    unsigned j = (a+i) & (captureSize-1);
    l[i] = capture.pcm[0][j];
    right[i] = capture.pcm[1][j];
  }
  capture.read.store(a+count);
  return count;
}
#include "Sofa/hrtf/mysofa.h"
#include <memory>
constexpr int B = 512, N = 1024;
struct Spectrum {
  float l[N]{}, r[N]{};
  DSPSplitComplex split() { return {l, r}; }
};
struct FFT {
  FFTSetup setup = vDSP_create_fftsetup(10, kFFTRadix2);
  ~FFT() { vDSP_destroy_fftsetup(setup); }
  void run(Spectrum &s, int direction = FFT_FORWARD) {
    auto d = s.split();
    vDSP_fft_zip(setup, &d, 1, 10, direction);
  }
};
using Filter = vector<Spectrum>;
constexpr int EQSize = 128;
using Equalizer = array<float, EQSize>;
struct DirectionMix {
  array<int, 8> index{};
  array<float, 8> weight{};
  float responseGain = 1.f;
  bool operator==(const DirectionMix &other) const {
    return index == other.index && weight == other.weight && responseGain == other.responseGain;
  }
};
struct BRBank {
  MYSOFA_HRTF *h = nullptr;
  MYSOFA_LOOKUP *tree = nullptr;
  FFT fft;
  Filter tail;
  int length = 0;
  bool infoShort = false;
  Equalizer eq{}, clarityEQ{};
  vector<int> arrival;

  // Uniform solid-angle sampling prevents dense polar rows dominating the
  // average. Use the same minimum-phase correction for both ears, preserving
  // phase differences.
  void prepare(int rate) {
    eq[0] = clarityEQ[0] = 1;
    arrival.resize(2 * h->M);
    for (size_t i = 0; i < arrival.size(); i++) {
      const float *ir = h->DataIR.values + i * h->N;
      int end = min(int(h->N), max(64, rate / 200));
      float peak = 0;
      vDSP_maxmgv(ir, 1, &peak, end);
      int k = 0;
      while (k + 1 < end && fabsf(ir[k]) < peak * .17f)
        ++k;
      arrival[i] = k;
    }
    if (h->M < 4)
      return;
    constexpr int samples = 2048;
    vector<int> hits(h->M);
    for (int j = 0; j < samples; ++j) {
      float elevation = asinf(1 - 2 * (j + .5f) / samples);
      hits[lookup(remainderf(j * 2.39996323f, 2 * M_PI), elevation, 1)]++;
    }
    double power[B + 1]{};
    for (unsigned m = 0; m < h->M; m++)
      if (hits[m]) {
        for (int ear = 0; ear < 2; ear++) {
          Spectrum s;
          auto ir = h->DataIR.values + (m * 2 + ear) * size_t(h->N);
          int start =
              clamp(arrival[m * 2 + ear] - 32, 0, max(0, int(h->N) - N));
          int n = min(N, int(h->N) - start);
          copy_n(ir + start, n, s.l);
          if (int(h->N) - start > N)
            for (int k = 0; k < 128; k++)
              s.l[N - 1 - k] *= .5f - .5f * cosf(M_PI * k / 128);
          fft.run(s);
          for (int k = 0; k <= B; k++)
            power[k] += hits[m] *
                        (double(s.l[k]) * s.l[k] + double(s.r[k]) * s.r[k]) /
                        (2 * samples);
        }
      }
    double peak = *max_element(power, power + B + 1);
    if (!isfinite(peak) || peak < 1e-12)
      return;
    auto design = [&](Equalizer &output, bool clarity) {
      Spectrum spec;
      for (int k = 0; k <= B; k++) {
        // Smooth power over a third octave. Hold LF correction below 180 Hz,
        // progressively reduce boost above 12 kHz and never invert deep notches.
        double freq = double(k) * rate / N;
        double center = clamp(freq, 180., min(16000., rate * .42)) * N / rate;
        double sigma = max(.85, center * .10);
        double total = 0, w = 0;
        for (int j = max(1, int(center - 3 * sigma));
             j <= min(B, int(center + 3 * sigma)); ++j) {
          double z = (j - center) / sigma, a = exp(-.5 * z * z);
          total += power[j] * a;
          w += a;
        }
        double db = -10 * log10(max(total / max(w, 1e-9), peak * 1e-3));
        double ceiling = 10.5 - 6 * clamp((freq - 12000) / 4000., 0., 1.);
        double correction = clamp(db, -15., ceiling);
        // Broad presence lift with a roll-off before the top octave.
        // Keep the existing safety ceiling on inverse-filter gain.
        if (clarity) {
          double z = log2(max(freq, 1.) / 8200.);
          double high = clamp((freq - 10200.) / 3400., 0., 1.);
          correction += 3.35 * exp(-.5 * z * z / (.57 * .57))
                        - 1.7 * high * high * (3 - 2 * high);
          correction = clamp(correction, -15., ceiling);
        }
        spec.l[k] = float(correction * log(10.) / 20);
        if (k && k < B)
          spec.l[N - k] = spec.l[k];
      }
      fft.run(spec, FFT_INVERSE);
      for (int i = 0; i < N; i++) {
        spec.l[i] *= (i == 0 || i == B ? 1.f : i < B ? 2.f : 0.f) / N;
        spec.r[i] = 0;
      }
      fft.run(spec);
      for (int i = 0; i < N; i++) {
        float mag = expf(spec.l[i]);
        spec.l[i] = mag * cosf(spec.r[i]);
        spec.r[i] = mag * sinf(spec.r[i]);
      }
      fft.run(spec, FFT_INVERSE);
      for (int k = 0; k < EQSize; k++) {
        float taper = k < EQSize / 2
                          ? 1.f
                          : .5f + .5f * cosf(M_PI * (2.f * k / EQSize - 1));
        output[k] = spec.l[k] * taper / N;
      }
    };
    design(eq, false);
    design(clarityEQ, true);
  }
  bool volumeGrid = false;
  bool matchesVolumeGrid() const {
    char key[] = "Title";
    auto title = mysofa_getAttribute(h->attributes, key);
    if (!title || strcmp(title, "Music volume ADM normalized XYZ 5x5x3") ||
        h->M != 75 || h->SourcePosition.elements != 225) return false;
    for (int i = 0; i < 75; ++i) {
      const float *xyz = h->SourcePosition.values + 3*i;
      if (fabsf(xyz[0] - (i/5%5-2)*.5f) > .0001f ||
          fabsf(xyz[1] + (i%5-2)*.5f) > .0001f ||
          fabsf(xyz[2] - (i/25)*.5f) > .0001f) return false;
    }
    return true;
  }

  // Head rotation can move a corner outside the measured ADM box.
  // Intersect the listener ray with its surface to preserve direction.
  // The grid has no measurements below ear level.
  DirectionMix volumeNeighbors(float front, float left, float up) const {
    const float scale = 1.f / max(1.f, max(up, max(fabsf(front), fabsf(left))));
    front *= scale;
    left *= scale;
    up *= scale;
    const float x = clamp(2-2*left,0.f,4.f), y = clamp(2+2*front,0.f,4.f),
                z = clamp(2*up,0.f,2.f);
    const int i = min(3,int(x)), j = min(3,int(y)), k = min(1,int(z));
    const float a = x-i, b = y-j, c = z-k;
    // Approximate the loss between grid nodes with a symmetric power
    // correction up to 0.5 dB per axis. Restore the 0.495 dB removed
    // by front normalization of this bank (median across 75 sweeps).
    const float power = a*(1-a) + b*(1-b) + c*(1-c);
    const float correction = expf(0.11512925465f * (0.495f + 2.f*power));
    DirectionMix mix;
    mix.responseGain = correction;
    for (int n = 0; n < 8; ++n) {
      mix.index[n] = i+(n&1) + 5*(j+((n>>1)&1)) + 25*(k+(n>>2));
      mix.weight[n] = (n&1 ? a : 1-a)*(n&2 ? b : 1-b)*(n&4 ? c : 1-c);
    }
    return mix;
  }
  DirectionMix neighbors(float az, float el, float radius) {
    if (volumeGrid)
      return volumeNeighbors(radius*cosf(az)*cosf(el),radius*sinf(az)*cosf(el),radius*sinf(el));
    radius = clamp(radius, tree->radius_min, tree->radius_max);
    float x = radius * cosf(az) * cosf(el), y = radius * sinf(az) * cosf(el),
          z = radius * sinf(el);
    // The fifth distance supplies a continuous taper at the support boundary.
    float dist[5] = {INFINITY, INFINITY, INFINITY, INFINITY, INFINITY};
    int ids[5]{};
    for (unsigned i = 0; i < h->M; i++) {
      auto p = h->SourcePosition.values + 3 * i;
      float dx = p[0] - x, dy = p[1] - y, dz = p[2] - z,
            d = dx * dx + dy * dy + dz * dz;
      if (d >= dist[4])
        continue;
      int j = 4;
      while (j > 0 && d < dist[j - 1]) {
        dist[j] = dist[j - 1];
        ids[j] = ids[j - 1];
        --j;
      }
      dist[j] = d;
      ids[j] = i;
      if (d < 1e-12f)
        break;
    }
    DirectionMix result;
    result.index[0] = ids[0];
    result.weight[0] = 1;
    if (dist[0] < 1e-12f)
      return result;
    float total = 0;
    for (int j = 0; j < 4 && isfinite(dist[j]); j++) {
      float a = max(0.f, 1 - dist[j] / dist[4]);
      result.index[j] = ids[j];
      result.weight[j] = a * a / dist[j];
      total += result.weight[j];
    }
    if (total > 0) {
      for (float &v : result.weight)
        v /= total;
    } else
      result.weight[0] = 1;
    return result;
  }
  void interpolate(Filter &filter, const DirectionMix &mix, float gain, float itd = 0) {
    gain *= mix.responseGain;
    if (mix.weight[0] == 1 && itd == 0) {
      add(filter, mix.index[0], gain, 0);
      return;
    }
    for (int ear = 0; ear < 2; ear++) {
      float target = 0;
      for (int j = 0; j < (volumeGrid ? 8 : 4); j++)
        target += arrival[2 * mix.index[j] + ear] * mix.weight[j];
      for (int j = 0; j < (volumeGrid ? 8 : 4); j++) {
        if (!mix.weight[j])
          continue;
        int id = mix.index[j] * 2 + ear;
        float delay =
            h->DataDelay.elements
                ? h->DataDelay.values[h->DataDelay.elements == 2 ? ear : id]
                : 0;
        // Align the direct arrivals before blending short HRIRs to reduce comb
        // filtering.
        if (infoShort && !volumeGrid)
          delay += clamp(target - arrival[id], -12.f, 12.f);
        // The measured grid has 150 samples of pre-roll at 48 kHz.
        // Split the shift between ears to keep the mean arrival time fixed.
        delay += (ear ? .5f : -.5f) * itd;
        int base = int(floorf(delay));
        float t = delay - base;
        float coeff[] = {-t * (t - 1) * (t - 2) / 6,
                         (t + 1) * (t - 1) * (t - 2) / 2,
                         -(t + 1) * t * (t - 2) / 2, (t + 1) * t * (t - 1) / 6};
        auto ir = h->DataIR.values + size_t(id) * h->N;
        for (int k = 0; k < 4; k++) {
          float scale = coeff[k] * gain * mix.weight[j];
          if (!scale)
            continue;
          for (int part = 0; part < int(filter.size()); part++) {
            int offset = part * B - base - k + 1;
            int lo = max(0, -offset), hi = min(B, int(h->N) - offset);
            if (hi <= lo)
              continue;
            auto dest = (ear ? filter[part].r : filter[part].l) + lo;
            vDSP_vsma(ir + (offset + lo), 1, &scale, dest, 1, dest, 1, hi - lo);
          }
        }
      }
    }
  }
  ~BRBank() {
    if (tree)
      mysofa_lookup_free(tree);
    if (h)
      mysofa_free(h);
  }
  int lookup(float az, float el, float radius) {
    float p[] = {radius * cosf(az) * cosf(el), radius * sinf(az) * cosf(el),
                 radius * sinf(el)};
    return max(0, mysofa_lookup(tree, p));
  }
  void add(Filter &f, int m, float scale, int offset) {
    for (int ear = 0; ear < 2; ear++) {
      int index = m * 2 + ear;
      float delay =
          h->DataDelay.elements
              ? h->DataDelay.values[h->DataDelay.elements == 2 ? ear : index]
              : 0;
      auto samples = h->DataIR.values + size_t(index) * h->N;
      int shift = int(delay);
      float mix = delay - shift;
      for (int i = max(0, offset - shift - 1);
           i < min(int(h->N), int(f.size()) * B + offset - shift); i++) {
        for (int j = 0; j < 2; j++) {
          int k = i + shift + j - offset;
          if (k < 0 || k >= int(f.size()) * B)
            continue;
          auto &s = f[k / B];
          (ear ? s.r : s.l)[k % B] += samples[i] * scale * (j ? mix : 1 - mix);
        }
      }
    }
  }
};
static BRBank *prepareBank(MYSOFA_HRTF *h, int rate, BRInfo *info, int *length) {
  unique_ptr<BRBank> b(new BRBank);
  b->h = h;
  if (!h || !h->SourcePosition.values || !h->DataIR.values ||
      !h->DataSamplingRate.values || h->R != 2 || h->C != 3 || !h->M || !h->N ||
      h->DataSamplingRate.elements != 1 ||
      h->SourcePosition.elements != 3ull * h->M ||
      h->DataIR.elements != 2ull * h->M * h->N ||
      (h->DataDelay.elements && h->DataDelay.elements != 2 &&
       h->DataDelay.elements != 2 * h->M))
    return nullptr;
  float sr = h->DataSamplingRate.values[0];
  if (!(sr >= 8000 && sr <= 384000))
    return nullptr;
  b->infoShort = h->N <= 4096;
  *info = {int(sr), int(h->M), int(h->N)};
  if (!rate)
    rate = int(sr);
  if (rate < 8000 || rate > 384000 ||
      ceil(double(h->N) * rate / sr) * 2 * h->M > 500000000 ||
      mysofa_resample(h, rate))
    return nullptr;
  float delay = 0;
  for (unsigned i = 0; i < h->DataDelay.elements; i++) {
    float d = h->DataDelay.values[i];
    if (!(d >= 0 && d <= rate))
      return nullptr;
    delay = max(delay, d);
  }
  for (unsigned i = 0; i < h->DataIR.elements; i++)
    if (!isfinite(h->DataIR.values[i]))
      return nullptr;
  mysofa_tocartesian(h);
  for (unsigned i = 0; i < h->SourcePosition.elements; i++)
    if (!isfinite(h->SourcePosition.values[i]))
      return nullptr;
  if (!(b->tree = mysofa_lookup_init(h)))
    return nullptr;
  *length = b->length = int(h->N) + int(ceil(delay));
  if (*length > 2048 && (info->taps > 4096 || *length > 8192)) {
    b->tail.resize((*length - 2048 + B - 1) / B);
    b->add(b->tail, b->lookup(0, 0, 1), 1, 2048);
    for (auto &s : b->tail)
      b->fft.run(s);
  }
  b->volumeGrid = b->matchesVolumeGrid();
  b->prepare(rate);
  *length += EQSize - 1;
  return b.release();
}
BRBank *brLoad(const char *path, int rate, BRInfo *info, int *length) {
  int err = 0;
  return prepareBank(mysofa_load(path, &err), rate, info, length);
}
// 10-degree grid with one sample at each pole. Samples are [direction, ear, tap].
BRBank *brSystemBank(const float *data, int count, int rate, BRInfo *info, int *length) {
  if (!data || count != 614 * 2 * 1024) return nullptr;
  auto h = static_cast<MYSOFA_HRTF *>(calloc(1, sizeof(MYSOFA_HRTF)));
  if (!h) return nullptr;
  h->M = 614; h->N = 1024; h->R = 2; h->C = 3; h->E = h->I = 1;
  auto allocArray = [](MYSOFA_ARRAY &a, int n) {
    a.elements = n;
    a.values = static_cast<float *>(calloc(n, sizeof(float)));
    return a.values != nullptr;
  };
  auto &pos = h->SourcePosition;
  pos.attributes = static_cast<MYSOFA_ATTRIBUTE *>(calloc(1, sizeof(MYSOFA_ATTRIBUTE)));
  if (!pos.attributes || !(pos.attributes->name = strdup("Type")) ||
      !(pos.attributes->value = strdup("cartesian")) ||
      !allocArray(pos, 614 * 3) || !allocArray(h->DataIR, count) ||
      !allocArray(h->DataSamplingRate, 1) || !allocArray(h->DataDelay, 2)) {
    mysofa_free(h);
    return nullptr;
  }
  h->DataSamplingRate.values[0] = 48000;
  copy_n(data, count, h->DataIR.values);
  int i = 0;
  for (int e = -90; e <= 90; e += 10)
    for (int a = 0; a < 360; a += abs(e) == 90 ? 360 : 10) {
      float az = a * M_PI / 180, el = e * M_PI / 180;
      pos.values[i++] = cosf(az) * cosf(el);
      pos.values[i++] = sinf(az) * cosf(el);
      pos.values[i++] = sinf(el);
    }
  return prepareBank(h, rate, info, length);
}
void brUnload(BRBank *b) { delete b; }
struct Voice {
  float speakerL = 0, speakerR = 0;
  float bass = 0, air = 0, boost = 0, damping = 0, gain = 0, low = 0;
  array<DirectionMix, 3> mix{};
  array<float, 7> direction{};
  Filter filter;
};
#include "VirtualRoom.hpp"
struct BRDSP {
  VirtualRoom space;
  int rate;
  FFT fft;
  vector<Voice> voices;
  vector<Spectrum> sums;
  size_t cursor = 0;
  Spectrum overlap;
  Filter tail;
  float wet = 1, limit = 1;
  Equalizer previousEQ{};
  float history[2][B + EQSize - 1]{};
  float eqAmount = 0, previousTrim = 1, linkedGain = 1;
  BRBank *last = nullptr;
  struct Reflection {
    vector<float> line;
    size_t pos = 0;
    float feedback = 0;
  };
  array<Reflection, 4> reflections;
  float speakerMix = 0;
  float roomMix = 0;
  // Unity-peak bandpass on the mid channel, Q = 2.4. Keep state warm at bypass.
  float presenceGain = 0, bp = 0, a1 = 0, a2 = 0, z1 = 0, z2 = 0;
  vector<float> subHistory;
  int subIndex = 0, subDelay = 0;
  BRDSP(int r, int n) : space(r, n), rate(r), voices(n), subHistory(r / 100 + 2) {
    if (r >= 16000) {
      float omega = 2 * M_PI * 6800 / r;
      float alpha = sinf(omega) / 4.8f;
      bp = alpha / (1 + alpha);
      a1 = -2 * cosf(omega) / (1 + alpha);
      a2 = (1 - alpha) / (1 + alpha);
    }
    const float seconds[] = {.0097f, .0131f, .0179f, .0233f};
    for (int k = 0; k < 4; ++k) {
      reflections[k].line.resize(max(1, int(roundf(seconds[k] * r))));
      reflections[k].feedback = powf(.001f, seconds[k] / .195f);
    }
  }
  // Orthogonal feedback matrix. Keep separate left/right sends and exclude LFE.
  void room(float (&audio)[2][B], float target) {
    if (!last)
      roomMix = target;
    if (roomMix == 0 && target == 0)
      return;
    for (int i = 0; i < B; ++i) {
      float d[4];
      for (int k = 0; k < 4; ++k)
        d[k] = reflections[k].line[reflections[k].pos];
      float mid = .5f * (audio[0][i] + audio[1][i]);
      float side = .5f * (audio[0][i] - audio[1][i]);
      float send[] = {mid, side, -mid, -side};
      float mean2 = .5f * (d[0] + d[1] + d[2] + d[3]);
      for (int k = 0; k < 4; ++k) {
        auto &r = reflections[k];
        float v = send[k] + r.feedback * (mean2 - d[k]);
        r.line[r.pos] = fabsf(v) > 1e-20f ? v : 0;
        if (++r.pos == r.line.size())
          r.pos = 0;
      }
      float g = .70710678f * (roomMix + (target - roomMix) * (i + 1) / B);
      audio[0][i] += g * (d[0] + d[1]);
      audio[1][i] += g * (d[3] - d[2]);
    }
    if (target == 0)
      for (auto &r : reflections)
        fill(r.line.begin(), r.line.end(), 0.f);
    roomMix = target;
  }
  // Left and right IRs occupy real and imaginary time lanes. The input is real.
  void accumulate(Spectrum input, Filter &f, int offset) {
    if (f.empty())
      return;
    fft.run(input);
    auto x = input.split();
    for (size_t k = 0; k < f.size(); k++) {
      auto h = f[k].split(),
           y = sums[(cursor + offset + k) % sums.size()].split();
      vDSP_zvma(&x, 1, &h, 1, &y, 1, &y, 1, N);
    }
  }
  void process(BRBank *bank, const float *pcm, const BRPoint *points,
               BRControls c, float *out) {
    bool change = last != bank;
    const size_t requiredSlots = max(size_t(8), bank->tail.empty()
        ? size_t((bank->length + B - 1) / B) : 4 + bank->tail.size());
    if (sums.size() < requiredSlots) {
      if (cursor)
        rotate(sums.begin(), sums.begin() + cursor, sums.end());
      cursor = 0;
      sums.resize(requiredSlots);
    }
    if (bank->infoShort)
      c.wet = 1;
    if (!last) {
      wet = c.wet;
      limit = c.limit;
    }
    Spectrum send;
    float lfe[B]{}, roomInput[B], stereo[2][B]{};
    const float targetSpeaker = c.speakers ? 1.f : 0.f;
    if (!last) speakerMix = targetSpeaker;
    const bool monitor = targetSpeaker > 0 || speakerMix > 0;
    bool virtualRoom = space.begin(c, bank->infoShort);
    const bool useMetres = bank->infoShort && (c.roomEnabled || c.earlyMix > 0 || c.lateMix > 0);
    float pitch = c.pitch * M_PI / 180,
          alpha = 1 - expf(-2 * M_PI * 120 / rate);
    for (int j = 0; j < int(voices.size()); j++) {
      auto &v = voices[j];
      auto p = points[j];
      float radius = hypotf(hypotf(p.x, p.y), p.z);
      // A direction is undefined at the listener. Fade single-shell cues
      // into a fixed centre response inside the inner quarter of a unit.
      const float u = min(1.f, radius * 4.f);
      const float lateralWeight = u*u*(3.f-2.f*u);
      float az = atan2f(-p.x, p.y) - c.yaw * M_PI / 180;
      float front = hypotf(p.x, p.y) * cosf(az),
            left = hypotf(p.x, p.y) * sinf(az);
      float x = front * cosf(pitch) + p.z * sinf(pitch),
            z = p.z * cosf(pitch) - front * sinf(pitch);
      const float metres = (useMetres || virtualRoom) && !p.lfe
          ? space.sourceRadius(x, left, z, radius) : radius;
      // A single measurement shell has no radial interpolation. Preserve the
      // original dry filter key across room toggles, including SOFA roundoff.
      const bool radialBank = bank->tree->radius_max - bank->tree->radius_min > 1e-4f;
      const float filterRadius = useMetres && radialBank && !bank->volumeGrid ? metres : radius;
      if (useMetres) radius = metres;
      az = atan2f(left, x);
      float el = atan2f(z, hypotf(x, left));
      float width = clamp(p.width, 0.f, 1.f) * M_PI * 0.75;
      const float focus = clamp(c.localization, 0.f, 1.f);
      const float side = lateralWeight * left / max(1e-6f, filterRadius);
      // A partial interaural delay supplements the measured cues. Reduce
      // it for broad objects and sources close to the listener.
      const float itd = bank->volumeGrid && !c.speakers
          ? focus * .00036f * rate * side * min(1.f, filterRadius)
            * (1.f-clamp(p.width,0.f,1.f)) : 0.f;
      array<float, 7> direction{az, el, filterRadius, width,
          radialBank ? 1.f : lateralWeight, itd, bank->volumeGrid && !c.speakers ? focus : 0.f};
      bool update = change || direction != v.direction;
      if (update) {
        v.direction = direction;
        v.mix[0] = bank->neighbors(az, el, bank->volumeGrid ? filterRadius : max(.01f, filterRadius));
        if (width) {
          v.mix[1] = bank->neighbors(az - width, el, bank->volumeGrid ? filterRadius : max(.01f, filterRadius));
          v.mix[2] = bank->neighbors(az + width, el, bank->volumeGrid ? filterRadius : max(.01f, filterRadius));
        }
        // B+ headphone balance. Ease from front wide to side, then rear.
        // Scale both ears together before the existing filter crossfade.
        if (bank->volumeGrid && !c.speakers && !p.lfe) {
          const float angle = fabsf(az)*(180.f/float(M_PI));
          const float sector = clamp((angle-60.f)/30.f,0.f,1.f);
          const float rear = clamp((angle-90.f)/45.f,0.f,1.f);
          const auto ease = [](float t) { return t*t*(3.f-2.f*t); };
          const float horizontal = cosf(el);
          const float db = (.6f*ease(sector) + .4f*ease(rear)) *
                           horizontal*horizontal*lateralWeight*(1.f-clamp(p.width,0.f,1.f));
          if (db > 0) {
            const float trim = expf(.11512925465f*db);
            for (int k=0; k<(width ? 3 : 1); ++k)
              v.mix[k].responseGain *= trim;
          }
        }
      }
      bool fade = update && !v.filter.empty();
      float boost = c.distance ? max(0.f, 1 - radius) : 0;
      float damping = c.distance ? 1 - expf(-.12f * max(0.f, radius - 1)) : 0;
      if (!last) {
        v.gain = c.gain;
        v.low = c.low;
        v.boost = boost;
        v.damping = damping;
      }
      // Preserve ordinary stereo at +/-30 degrees. Attenuate the rear
      // hemisphere and contract elevated or broad sources toward the centre.
      float gL = 0, gR = 0;
      if (!p.lfe) {
        const float norm = max(1e-6f,hypotf(hypotf(x,left),z));
        const float pan = lateralWeight * clamp(2.f*left/norm,-1.f,1.f) * (1.f-clamp(p.width,0.f,1.f));
        const float level = 1.f + .28f*min(0.f,x/norm);
        gL = level*sqrtf(.5f*(1.f+pan));
        gR = level*sqrtf(.5f*(1.f-pan));
        if (!last) { v.speakerL = gL; v.speakerR = gR; }
      }
      Spectrum old, current;
      for (int i = 0; i < B; i++) {
        float a = float(i + 1) / B, s = pcm[i * voices.size() + j];
        if (!isfinite(s))
          s = 0;
        v.bass += alpha * (s - v.bass);
        if (p.lfe) {
          s = (s + (v.bass - s) * (v.low + a * (c.low - v.low))) *
              (v.gain + a * (c.gain - v.gain));
          lfe[i] += s;
          continue;
        }
        v.air += .42f * (s - v.air);
        s += (v.air - s) * (v.damping + a * (damping - v.damping)) +
             v.bass * (v.boost + a * (boost - v.boost));
        if (virtualRoom) roomInput[i] = s;
        send.l[i] += s * (wet + a * (c.wet - wet));
        // Complementary smoothstep keeps the slope continuous at block edges.
        float blend = a * a * (3.f - 2.f * a);
        if (monitor) {
          stereo[0][i] += s*(v.speakerL+blend*(gL-v.speakerL));
          stereo[1][i] += s*(v.speakerR+blend*(gR-v.speakerR));
        }
        old.l[i] = fade ? s * (1 - blend) : 0;
        current.l[i] = s - old.l[i];
      }
      v.speakerL = gL; v.speakerR = gR;
      v.gain = c.gain;
      v.low = c.low;
      v.boost = boost;
      v.damping = damping;
      if (p.lfe)
        continue;
      if (virtualRoom) {
        float arrival = 0;
        for (int k = 0; k < 8; ++k) {
          int id = v.mix[0].index[k] * 2;
          arrival += v.mix[0].weight[k] * min(bank->arrival[id], bank->arrival[id+1]);
        }
        space.reflect(j, roomInput, x, left, z, metres, arrival);
      }
      if (fade)
        accumulate(old, v.filter, 0);
      if (update) {

        v.filter.assign(bank->tail.empty() ? (bank->length + B - 1) / B : 4,
                        Spectrum{});
        const float directional = direction[4];
        if (directional < 1.f)
          bank->interpolate(v.filter, bank->neighbors(0, 0, 1), 1.f-directional);
        bank->interpolate(v.filter, v.mix[0], directional * (width ? .5f : 1.f), itd);
        if (width) {
          for (int k = 1; k < 3; k++)
            bank->interpolate(v.filter, v.mix[k], .25f * directional, itd);
        }
        if (direction[6] > 0 && !v.filter.empty()) {
          // Front and rear can share the same interaural delay. Shape
          // their spectra separately and retain the original room tail.
          const float depth = x / max(1.f,filterRadius);
          const float rear = direction[6]*max(0.f,-depth);
          const float frontSide = direction[6]*max(0.f,depth)*min(1.f,2.f*fabsf(side));
          // Approximate the opposite near/far ear spectral changes measured
          // at +/-150 degrees. Fade through the rear midline and for diffuse
          // sources. Limit processing to the onset, before room reflections.
          const float lateral = clamp(2.f*side,-1.f,1.f);
          const float strength = rear*(1.f-clamp(p.width,0.f,1.f));
          const float w = 2.f*M_PI*min(7250.f,.32f*rate)/rate;
          const float alpha = sinf(w)/3.2f;
          const int onsetEnd = min(int(v.filter.size())*B,int(.007f*rate));
          for (int ear = 0; ear < 2; ++ear) {
            const int reflection = int(rate*(.008f + (ear ? side : -side)*.001f));
            if (strength > 0) {
              const float ipsi = ear ? -lateral : lateral;
              const float db = strength*(-4.f-11.f*ipsi);
              const float A = powf(10.f,db/40.f);
              const float norm = 1.f/(1.f+alpha/A);
              const float gain = alpha*(A-1.f/A)*norm;
              const float pole = 2.f*cosf(w)*norm;
              const float damp = (1.f-alpha/A)*norm;
              float p1=0,p2=0;
              for (int i=0; i<onsetEnd; ++i) {
                auto &part = v.filter[i/B];
                auto &value = (ear ? part.r : part.l)[i%B];
                const float delta = gain*value+p1;
                p1 = pole*delta+p2;
                p2 = -gain*value-damp*delta;
                const float taper = min(1.f,float(onsetEnd-i)/(.002f*rate));
                value += taper*(delta + .50f*rear*(value+delta));
              }
            }
            if (frontSide == 0) continue;
            // Reverse traversal reads only unmodified direct samples.
            const int end = min(int(v.filter.size())*B, reflection+int(.006f*rate));
            for (int i=end-1; i>=reflection; --i) {
              auto &part=v.filter[i/B];
              const int j=i-reflection;
              auto &src=v.filter[j/B];
              const float taper = min(1.f,float(end-i)/max(1.f,.001f*rate));
              (ear ? part.r : part.l)[i%B] += taper*.19f*frontSide*(ear ? src.l : src.r)[j%B];
            }
          }
        }
        for (auto &s : v.filter)
          fft.run(s);
      }
      accumulate(current, v.filter, 0);
    }
    if (change) {
      if (last) {
        Spectrum old;
        for (int i = 0; i < B; i++) {
          old.l[i] = send.l[i] * (1 - float(i + 1) / B);
          send.l[i] -= old.l[i];
        }
        accumulate(old, tail, 4);
      }
      tail = bank->tail;
    }
    accumulate(send, tail, 4);
    auto &sum = sums[cursor];
    fft.run(sum, FFT_INVERSE);
    const auto &selected = c.clarity ? bank->clarityEQ : bank->eq;
    bool fadeEQ = last && previousEQ != selected;
    const int delay = int(roundf(clamp(c.lfeDelayMS, 0.f, 10.f) * rate / 1000));
    const int size = int(subHistory.size());
    if (!last) subDelay = delay;
    for (int i = 0; i < B; ++i) {
      subHistory[subIndex] = isfinite(lfe[i]) ? lfe[i] : 0;
      float old = subHistory[(subIndex + size - subDelay) % size];
      float next = subHistory[(subIndex + size - delay) % size];
      lfe[i] = old + (next - old) * float(i + 1) / B;
      if (++subIndex == size) subIndex = 0;
    }
    subDelay = delay;
    float channels[2][B], required[B], sub[B];
    float trim = powf(10.f, clamp(c.trimDB, -24.f, 0.f) / 20.f);
    if (!last) {
      previousEQ = selected;
      eqAmount = c.equalize;
      previousTrim = trim;
    }
    for (int ear = 0; ear < 2; ear++) {
      auto samples = history[ear];
      auto lane = ear ? sum.r : sum.l;
      auto carry = ear ? overlap.r : overlap.l;
      for (int i = 0; i < B; i++) {
        samples[EQSize - 1 + i] = lane[i] / N + carry[i];
        carry[i] = lane[B + i] / N;
      }
      float filtered[B], old[B];
      vDSP_conv(samples, 1, selected.data() + EQSize - 1, -1, filtered, 1, B,
                EQSize);
      if (fadeEQ)
        vDSP_conv(samples, 1, previousEQ.data() + EQSize - 1, -1, old, 1, B,
                  EQSize);
      for (int i = 0; i < B; i++) {
        float a = float(i + 1) / B;
        float wetEQ = eqAmount + (c.equalize - eqAmount) * a;
        float raw = samples[EQSize - 1 + i];
        float shaped =
            fadeEQ ? old[i] + a * (filtered[i] - old[i]) : filtered[i];
        float volume = previousTrim + (trim - previousTrim) * a;
        float value = (raw + (shaped - raw) * wetEQ) * volume;
        sub[i] = isfinite(lfe[i]) ? lfe[i] * volume : 0;
        channels[ear][i] = isfinite(value) ? value : 0;
      }
      memmove(samples, samples + B, sizeof(float) * (EQSize - 1));
    }
    if (monitor) {
      const float step = 1.f / (.024f * rate);
      for (int i = 0; i < B; ++i) {
        speakerMix += clamp(targetSpeaker-speakerMix,-step,step);
        const float blend = speakerMix*speakerMix*(3.f-2.f*speakerMix);
        const float gain = previousTrim+(trim-previousTrim)*float(i+1)/B;
        for (int ear = 0; ear < 2; ++ear)
          channels[ear][i] = channels[ear][i]*(1-blend) + stereo[ear][i]*gain*blend;
      }
    }
    float targetPresence = c.speakers ? 0.f : powf(10.f, clamp(c.presenceDB, 0.f, 1.5f) / 20.f) - 1;
    if (!last) presenceGain = targetPresence;
    if (virtualRoom) space.mix(channels, previousTrim, trim);
    room(channels, !c.speakers && bank->infoShort ? clamp(c.room, 0.f, .2f) : 0.f);
    for (int i = 0; i < B; ++i) {
      float mid = .5f * (channels[0][i] + channels[1][i]);
      float band = bp * mid + z1;
      z1 = z2 - a1 * band;
      z2 = -bp * mid - a2 * band;
      float gain = presenceGain + (targetPresence - presenceGain) * float(i + 1) / B;
      float extra = gain * band + sub[i];
      channels[0][i] += extra;
      channels[1][i] += extra;
    }
    presenceGain = targetPresence;
    if (fabsf(z1) + fabsf(z2) < 1e-20f) z1 = z2 = 0;
    previousTrim = trim;
    eqAmount = c.equalize;
    previousEQ = selected;
    // Stereo-linked gain. Anticipate peaks within the rendered block, then
    // smoothly recover across blocks without delaying the playback clock.
    constexpr float ceiling = .94406088f;
    float attack = 1.f / max(1.f, .0015f * rate);
    float release = 1 - expf(-1.f / (.070f * rate));
    float ahead = 1;
    for (int i = B - 1; i >= 0; i--) {
      float peak = max(abs(channels[0][i]), abs(channels[1][i]));
      float target = peak > ceiling ? ceiling / peak : 1.f;
      ahead = required[i] = min(target, ahead + attack);
    }
    for (int i = 0; i < B; i++) {
      linkedGain = min(required[i], linkedGain + (1 - linkedGain) * release);
      float amount = limit + (c.limit - limit) * float(i + 1) / B;
      float g = (1 - amount) + amount * linkedGain;
      out[2 * i] = channels[0][i] * g;
      out[2 * i + 1] = channels[1][i] * g;
    }
    sum = Spectrum{};
    cursor = (cursor + 1) % sums.size();
    last = bank;
    wet = c.wet;
    limit = c.limit;
  }
};
BRDSP *brStart(int r, int n) { return new BRDSP(r, n); }
BRRoomLevels brRoomLevels(const BRDSP *d) {
  return {d->space.earlyPeak, d->space.latePeak};
}
void brEnd(BRDSP *d) { delete d; }
void brRender(BRDSP *d, BRBank *b, const float *p, const BRPoint *v,
              BRControls c, float *o) {
  d->process(b, p, v, c, o);
}

// Best-effort output tap. Contention drops a display update, never audio.
namespace {
atomic_flag scopeBusy = ATOMIC_FLAG_INIT;
float scopePCM[4096]{};
uint64_t scopeFrames = 0;
}
void brScopeFeed(const float *left, const float *right, int count) {
  if (scopeBusy.test_and_set(memory_order_acquire)) return;
  for (int i = max(0, count - 2048); i < count; ++i) {
    auto index = 2 * ((scopeFrames + i) & 2047);
    scopePCM[index] = left[i];
    scopePCM[index + 1] = right[i];
  }
  scopeFrames += count;
  scopeBusy.clear(memory_order_release);
}
uint64_t brScopeRead(float *out) {
  if (scopeBusy.test_and_set(memory_order_acquire)) return 0;
  auto frames = scopeFrames;
  auto start = 2 * (frames & 2047);
  copy(scopePCM + start, scopePCM + 4096, out);
  copy(scopePCM, scopePCM + start, out + 4096 - start);
  scopeBusy.clear(memory_order_release);
  return frames;
}
