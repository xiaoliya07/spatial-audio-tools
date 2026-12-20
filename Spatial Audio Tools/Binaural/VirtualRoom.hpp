#pragma once
#include <algorithm>
#include <array>
#include <cmath>
#include <vector>

// First-order image paths are relative to the dry arrival. Only the reflected
// field uses this compact ear model. The dry signal retains its SOFA response.
class VirtualRoom {
  struct Tap {
    int lag = 0;
    float fraction = 0, gain = 0;
  };
  using Paths = std::array<Tap, 12>;
  struct Source {
    Paths previous{};
    int position = 0;
    float damped = 0, bass = 0;
    std::vector<float> history;
    float read(const Tap &tap) const {
      int index = position - tap.lag;
      if (index < 0) index += int(history.size());
      int older = index ? index - 1 : int(history.size()) - 1;
      return tap.gain * (history[index] + tap.fraction * (history[older] - history[index]));
    }
  };
  struct Line {
    std::vector<float> data;
    unsigned pos = 0;
    float gain = 0;
    unsigned delay = 1;
    float read(unsigned lag) const {
      return data[pos >= lag ? pos - lag : pos + data.size() - lag];
    }
  };
  int rate;
  std::vector<Source> sources;
  std::array<Line, 8> lines;
  float field[2][B]{};
  float early = 0, late = 0, area = 0, distance = 0, rt = 0;
  float previousEarly = 0, previousLate = 0;
  bool running = false;
  static constexpr float ms[8] = {13.3f, 17.9f, 19.7f, 23.3f, 27.7f, 31.1f, 37.3f, 41.9f};
  float depth = 0, earHeight = 1.2f, width = 0, height = 0, scale = 1;
  Paths paths(float front, float left, float up, float radius, float arrival) const {
    const float dimensions[] = {depth, width, height};
    const float offset[] = {-.04f * dimensions[0], 0, height * .5f - earHeight};
    float unit = hypotf(hypotf(front, left), up);
    float dir[] = {1,0,0};
    if (unit > 0) {
      dir[0] = front/unit;
      dir[1] = left/unit;
      dir[2] = up/unit;
    }
    Paths result{};
    int k = 0;
    for (int axis = 0; axis < 3; ++axis) {
      for (int sign : {-1, 1}) {
        float image[] = {radius * dir[0], radius * dir[1], radius * dir[2]};
        image[axis] = sign * dimensions[axis] + 2 * offset[axis] - image[axis];
        float length = hypotf(hypotf(image[0], image[1]), image[2]);
        float lateral = image[1] / length;
        for (int ear : {1, -1}) {
          float ipsi = ear * lateral;
          float lag = arrival + rate * ((length - radius) / 343.f + .00032f * (1 - ipsi));
          lag = std::clamp(lag, 0.f, .32f * rate);
          result[k++] = {int(lag), lag - floorf(lag),
                         (axis == 2 && sign < 0 ? .22f : .38f) * radius / length * sqrtf(1 + .76f * ipsi)};
        }
      }
    }
    return result;
  }
public:
  VirtualRoom(int r, int count) : rate(r), sources(count) {
    for (auto &s : sources) s.history.resize(int(.32f * rate) + 3);
    for (int j = 0; j < 8; ++j)
      lines[j].data.resize(int(ceilf(ms[j] * .005f * rate)) + 2);
  }
  float sourceRadius(float front, float left, float up, float raw) const {
    if (raw <= 0) return 0;
    const float limit[] = {depth * (front >= 0 ? .46f : .54f), width * .5f,
                           up >= 0 ? height - earHeight : earHeight};
    const float direction[] = {front/raw, left/raw, up/raw};
    float wall = INFINITY;
    for (int axis = 0; axis < 3; ++axis)
      wall = std::min(wall, limit[axis] / std::max(.001f, fabsf(direction[axis])));
    // Unity slope through half the ray, smoothly approach 75% without stacking.
    const float metres = raw * distance;
    const float knee = wall * .5f, span = wall * .25f;
    if (metres <= knee) return metres;
    return knee + span * (metres - knee) / (span + (metres - knee));
  }
  float earlyPeak = 0, latePeak = 0;
  bool begin(const BRControls &c, bool allowed) {
    earlyPeak = latePeak = 0;
    area = std::clamp(c.area, 10.f, 1500.f);
    distance = std::clamp(c.listeningDistance, .5f, 5.f) * sqrtf(area / 32.f);
    rt = std::clamp(c.rt60, .1f, 3.f);
    early = allowed ? std::clamp(c.earlyMix, 0.f, 1.f) : 0;
    late = allowed ? std::clamp(c.lateMix, 0.f, .3f) : 0;
    const bool custom = c.roomWidth > 0 && c.roomDepth > 0 && c.roomHeight > c.earHeight && c.earHeight > 0;
    width = custom ? c.roomWidth : sqrtf(area / 1.35f);
    depth = custom ? c.roomDepth : 1.35f * width;
    height = custom ? c.roomHeight : 2.4f + .14f * width + .015f * area;
    earHeight = custom ? c.earHeight : 1.2f;
    if (!running && early == 0 && late == 0) return false;
    // Mean free path 4V/S, normalized to a studio and bounded for the delay buffers.
    float path = 2 * area * height / (area + (width + depth) * height);
    scale = std::clamp(path / 3.5f, .6f, 5.f);
    for (auto &ear : field) std::fill_n(ear, B, 0.f);
    return true;
  }
  void reflect(int j, const float *input, float front, float left, float up, float radius, float arrival) {
    auto &s = sources[j];
    auto next = paths(front, left, up, radius, arrival);
    if (!running) s.previous = next;
    float alpha = 1 - expf(-6.2831853f * 8500 / rate);
    float low = 1 - expf(-6.2831853f * 320 / rate);
    for (int i = 0; i < B; ++i) {
      s.damped += alpha * (input[i] - s.damped);
      if (fabsf(s.damped) < 1e-20f) s.damped = 0;
      s.bass += low * (s.damped - s.bass);
      if (fabsf(s.bass) < 1e-20f) s.bass = 0;
      s.history[s.position] = s.damped - .88f * s.bass;
      float t = float(i + 1) / B;
      for (int k = 0; k < 12; ++k) {
        float now = s.read(next[k]);
        float old = s.read(s.previous[k]);
        field[k & 1][i] += old + t * (now - old);
      }
      if (++s.position == int(s.history.size())) s.position = 0;
    }
    s.previous = next;
  }
  void mix(float (&audio)[2][B], float oldTrim, float trim) {
    float target[8];
    unsigned delay[8];
    for (int j = 0; j < 8; ++j) {
      delay[j] = unsigned(roundf(ms[j] * .001f * rate * scale)) | 1u;
      target[j] = powf(.001f, float(delay[j]) / (rate * rt));
      if (!running) {
        lines[j].gain = target[j];
        lines[j].delay = delay[j];
      }
    }
    if (!running) { previousEarly = early; previousLate = late; }
    for (int i = 0; i < B; ++i) {
      float t = float(i + 1) / B;
      float earlyGain = previousEarly + t * (early - previousEarly);
      float lateGain = previousLate + t * (late - previousLate);
      float volume = oldTrim + t * (trim - oldTrim);
      float d[8];
      for (int j = 0; j < 8; ++j) {
        auto &line = lines[j];
        float old = line.read(line.delay);
        d[j] = old + t * (line.read(delay[j]) - old);
      }
      // Normalized Hadamard feedback mixes both ears into every delay line.
      float mix[8];
      std::copy_n(d, 8, mix);
      for (int step = 1; step < 8; step *= 2)
        for (int base = 0; base < 8; base += step * 2)
          for (int k = base; k < base + step; ++k) {
            float a = mix[k], b = mix[k + step];
            mix[k] = a + b;
            mix[k + step] = a - b;
          }
      for (int j = 0; j < 8; ++j) {
        auto &line = lines[j];
        float feedback = line.gain + t * (target[j] - line.gain);
        float feed = field[j & 1][i] * (j < 4 ? .5f : -.5f);
        float v = feed + feedback * .35355339f * mix[j];
        line.data[line.pos] = fabsf(v) < 1e-20f ? 0 : v;
        if (++line.pos == line.data.size()) line.pos = 0;
      }
      // Orthogonal outputs decorrelate the tail. Reduce center buildup in
      // the reflections without changing any samples on the direct path.
      float center = .5f * (field[0][i] + field[1][i]);
      float diffuse[] = {.5f * (d[0] - d[2] + d[5] - d[7]),
                         .5f * (d[1] + d[3] - d[4] - d[6])};
      for (int ear = 0; ear < 2; ++ear) {
        float wide = center * .84f + (field[ear][i] - center) * 1.55f;
        earlyPeak = std::max(earlyPeak, fabsf(volume * earlyGain * wide));
        latePeak = std::max(latePeak, fabsf(volume * 1.65f * lateGain * diffuse[ear]));
        audio[ear][i] += volume * (earlyGain * wide + 1.65f * lateGain * diffuse[ear]);
      }
    }
    for (int j = 0; j < 8; ++j) {
      lines[j].gain = target[j];
      lines[j].delay = delay[j];
    }
    previousEarly = early;
    previousLate = late;
    running = early > 0 || late > 0;
    if (!running) {
      for (auto &s : sources) {
        s.damped = s.bass = 0;
        std::fill(s.history.begin(), s.history.end(), 0.f);
      }
      for (auto &line : lines) std::fill(line.data.begin(), line.data.end(), 0.f);
    }
  }
};
