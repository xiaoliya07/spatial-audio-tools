#include "Binaural.h"
#include <algorithm>
#include <cassert>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <vector>

static std::vector<float> render(BRBank *bank, float angle, float amplitude,
                                 bool limit, bool eq) {
  BRDSP *dsp = brStart(48000, 1);
  float az = angle * 3.14159265f / 180;
  BRPoint point{-sinf(az), cosf(az), 0, 0, 0};
  BRControls controls{1, 1, 0, 0, 0, 0, int(limit), int(eq), 0};
  std::vector<float> out(2048), input(512);
  input[0] = amplitude;
  for (int i = 0; i < 2; i++) {
    brRender(dsp, bank, input.data(), &point, controls, out.data() + 1024 * i);
    input[0] = 0;
  }
  brEnd(dsp);
  return out;
}
// RMS frequency response of correlated stereo at the left ear.
static double midrangeContrast(BRBank *bank, bool equalize) {
  auto left = render(bank, 30, .01f, false, equalize);
  auto right = render(bank, -30, .01f, false, equalize);
  auto band = [&](int low, int high) {
    double energy = 0;
    int count = 0;
    for (int bin = 1; bin < 4096; bin++) {
      double f = 48000. * bin / 8192;
      if (f < low || f >= high)
        continue;
      double re = 0, im = 0;
      for (int i = 0; i < 1024; ++i) {
        double angle = 2 * M_PI * i * bin / 8192;
        double value = left[2 * i] + right[2 * i];
        re += value * cos(angle);
        im -= value * sin(angle);
      }
      energy += re * re + im * im;
      ++count;
    }
    return 10 * log10(energy / count);
  };
  return band(2000, 4000) - band(250, 500);
}
int main(int argc, char **argv) {
  assert(argc == 2);
  {
    float left[3000], right[3000], snapshot[4096];
    for (int i = 0; i < 3000; ++i) {
      left[i] = float(i);
      right[i] = -left[i];
    }
    brScopeFeed(left, right, 3000);
    brScopeFeed(left, right, 512);
    assert(brScopeRead(snapshot) == 3512);
    for (int i = 0; i < 2048; ++i) {
      int index = (1464 + i) % 3000;
      assert(snapshot[2*i] == left[index] && snapshot[2*i+1] == right[index]);
    }
  }
  int length = 0;
  BRInfo info{};
  auto bank = brLoad(argv[1], 48000, &info, &length);
  assert(bank);
  for (int speakers : {0, 1}) {
    BRControls c{};
    c.speakers = speakers;
    float in[512] = {.25f}, left[1024], right[1024];
    for (int sign : {-1, 1}) {
      auto dsp = brStart(48000, 1);
      BRPoint pt{sign * .001f, 0, 0, 0, 0};
      brRender(dsp, bank, in, &pt, c, sign < 0 ? left : right);
      brEnd(dsp);
    }
    double delta = 0, energy = 0;
    for (int i = 0; i < 1024; ++i) {
      delta += pow(left[i]-right[i], 2);
      energy += left[i]*left[i];
    }
    assert(energy > 0 && delta < 1e-6*energy);
  }
  // Presence changes the mid signal by 1 dB at 6.8 kHz without changing side.
  {
    auto *dry = brStart(48000, 1);
    auto *wet = brStart(48000, 1);
    BRPoint point{-.5f, .8660254f, 0, 0, 0};
    BRControls c{};
    float input[512], a[1024], b[1024];
    double midDry = 0, midWet = 0;
    for (int j = 0; j < 12; ++j) {
      for (int i = 0; i < 512; ++i)
        input[i] = .1f * sin(2 * M_PI * 6800 * (512 * j + i) / 48000);
      c.presenceDB = 0;
      brRender(dry, bank, input, &point, c, a);
      c.presenceDB = j >= 3 ? 1 : 0;
      brRender(wet, bank, input, &point, c, b);
      for (int i = 0; i < 1024; i += 2) {
        assert(fabs((a[i] - a[i+1]) - (b[i] - b[i+1])) < 1e-6);
        if (j < 3) assert(a[i] == b[i] && a[i+1] == b[i+1]);
        if (j >= 5) {
          midDry += pow(a[i] + a[i+1], 2);
          midWet += pow(b[i] + b[i+1], 2);
        }
      }
    }
    assert(fabs(10 * log10(midWet / midDry) - 1) < .001);
    brEnd(dry);
    brEnd(wet);
  }
  // A delayed LFE impulse must survive a block boundary at both ears.
  {
    auto *engine = brStart(48000, 1);
    BRPoint sub{0, 1, 0, 0, 1};
    BRControls controls{1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4.2f};
    float input[512]{}, output[2048]{};
    input[511] = .25f;
    brRender(engine, bank, input, &sub, controls, output);
    input[511] = 0;
    brRender(engine, bank, input, &sub, controls, output + 1024);
    for (int i = 0; i < 2048; ++i)
      assert(output[i] == (i / 2 == 713 ? .25f : 0.f));
    brEnd(engine);
  }
  // A live change must match a sample-wise fade between two steady engines.
  {
    BRDSP *engines[]{brStart(48000, 1), brStart(48000, 1), brStart(48000, 1)};
    BRPoint point{0, 1, 0, 0, 0};
    float input[512], output[3][1024];
    for (int i = 0; i < 512; ++i)
      input[i] = .1f * sinf(2 * M_PI * 8000 * i / 48000);
    for (int block = 0; block < 4; ++block) {
      for (int j = 0; j < 3; ++j) {
        BRControls c{1, 1, 0, 0, 0, 0, 0, 1, 0,
                     int(j == 1 || (j == 2 && block > 0 && block < 3))};
        brRender(engines[j], bank, input, &point, c, output[j]);
      }
      double base = 0, enhanced = 0;
      for (int i = 0; i < 1024; ++i) {
        float ramp = float(i / 2 + 1) / 512;
        float mix = block == 0 ? 0 : block == 1 ? ramp : block == 2 ? 1 : 1 - ramp;
        float expected = output[0][i] + mix * (output[1][i] - output[0][i]);
        assert(fabsf(output[2][i] - expected) < 1e-6f);
        base += output[0][i] * output[0][i];
        enhanced += output[1][i] * output[1][i];
      }
      if (block == 2)
        assert(enhanced > base * 1.1 && enhanced < base * 2.5);
    }
    for (auto *engine : engines)
      brEnd(engine);
  }
  for (int sub = 0; sub <= 1; ++sub) {
    auto *engine = brStart(48000, 1);
    BRPoint center{0, 1, 0, 0, sub};
    BRControls c{1, 1, 0, 0, 0, 0, 0, 1, 0, 1, .16f};
    float in[512]{}, out[1024];
    in[0] = .25f;
    double tail = 0, residual = 0;
    for (int block = 0; block < 26; ++block) {
      brRender(engine, bank, in, &center, c, out);
      in[0] = 0;
      for (float sample : out) {
        assert(std::isfinite(sample));
        if (block >= 3 && block < 9)
          tail += sample * sample;
        if (block >= 24)
          residual += sample * sample;
      }
    }
    assert(sub ? tail == 0 : tail > 1e-10);
    assert(residual < 1e-9);
    brEnd(engine);
  }
  double original = midrangeContrast(bank, false),
         corrected = midrangeContrast(bank, true);
  printf("2–4 kHz minus 250–500 Hz: %.2f dB raw, %.2f dB equalized\n", original,
         corrected);
  assert(std::isfinite(corrected) && std::abs(corrected) < std::abs(original));
  auto raw = render(bank, 30, 1, false, true);
  float peak = 0;
  for (float a : raw)
    peak = std::max(peak, std::abs(a));
  assert(peak > 0);
  auto overload = render(bank, 30, 4 / peak, false, true);
  auto protectedSignal = render(bank, 30, 4 / peak, true, true);
  float maxOut = 0, ratioError = 0;
  for (int i = 0; i < 2048; i += 2) {
    float l = protectedSignal[i], r = protectedSignal[i + 1];
    assert(std::isfinite(l) && std::isfinite(r));
    maxOut = std::max({maxOut, std::abs(l), std::abs(r)});
    ratioError =
        std::max(ratioError, std::abs(l * overload[i + 1] - r * overload[i]));
  }
  assert(maxOut <= .944062f && maxOut > .94f && ratioError < .00001f);
  assert(render(bank, 30, .05f / peak, false, true) ==
         render(bank, 30, .05f / peak, true, true));
  printf("PASS stereo limiter: peak %.6f, linked error %.8f, quiet signal "
         "unchanged\n",
         maxOut, ratioError);
  auto previous = render(bank, 30, 1, false, false);
  int changed = 0;
  float worst = 0;
  for (int step = 1; step <= 50; step++) {
    auto next = render(bank, 30 + .1f * step, 1, false, false);
    double difference = 0, energy = 0;
    for (int i = 0; i < 2048; i++) {
      difference += std::pow(next[i] - previous[i], 2);
      energy += std::pow(previous[i], 2);
    }
    if (difference > 1e-12)
      changed++;
    worst = std::max(worst, float(sqrt(difference / energy)));
    previous = next;
  }
  printf("Angle sweep: %d/50 distinct steps, maximum relative change %.5f\n",
         changed, worst);
  assert(changed >= 45 && worst < .2f);
  auto roomIR = [&](float area, float distance, float early, float late, float rt, int sub, float radius = 1, int compensate = 0) {
    BRDSP *d = brStart(48000, 1);
    BRPoint position{0, radius, 0, 0, sub};
    BRControls c{};
    c.gain = 1;
    c.distance = compensate;
    c.roomEnabled = compensate;
    c.area = area;
    if (area == 1260) {
      c.roomWidth = 28;
      c.roomDepth = 45;
      c.roomHeight = 18;
      c.earHeight = 1.2f;
      c.roomEnabled = 1;
    }
    c.listeningDistance = distance;
    c.earlyMix = early;
    c.lateMix = late;
    c.rt60 = rt;
    std::vector<float> out(1024 * 200), in(512);
    in[0] = .25f;
    BRRoomLevels peak{};
    for (int j = 0; j < 200; ++j) {
      brRender(d, bank, in.data(), &position, c, out.data() + j * 1024);
      auto measured = brRoomLevels(d);
      peak.early = std::max(peak.early, measured.early);
      peak.late = std::max(peak.late, measured.late);
      in[0] = 0;
    }
    assert((peak.early > 0) == (!sub && early > 0));
    assert((peak.late > 0) == (!sub && late > 0));
    brEnd(d);
    return out;
  };
  auto bypass = roomIR(0,0,0,0,0,0);
  assert(bypass == roomIR(90,3,0,0,1,0));
  assert(roomIR(0,0,0,0,0,1) == roomIR(90,3,.4,.17,.85,1));
  for (float radius : {.25f,.5f,1.f,1.5f}) {
    assert(roomIR(90,2,.4,.12,.5,0,radius,1) == roomIR(90,2*radius,.4,.12,.5,0,1,1));
  }
  assert(roomIR(90,2,.4,.12,.5,0,.25f) != roomIR(90,2,.4,.12,.5,0,1.5f));
  assert(roomIR(90,2,0,0,.5,0,.25f,1) != roomIR(90,2,0,0,.5,0,1.5f,1));
  assert(roomIR(10,5,.4,.12,.5,0,1,1) != roomIR(10,5,.4,.12,.5,0,2,1));
  printf("PASS per-object radius, compensation and wall clipping\n");
  assert(roomIR(200,1,0,0,.5,0,1,1) == roomIR(128,1.25,0,0,.5,0,1,1));
  assert(roomIR(200,1,0,0,.5,0,1,1) != roomIR(32,1,0,0,.5,0,1,1));
  auto first = [&](float area, float distance) {
    auto ir = roomIR(area,distance,.5,0,.3,0);
    for (int i = 0; i < int(ir.size()); ++i)
      if (fabs(ir[i]-bypass[i]) > 1e-6) return i / 2;
    return -1;
  };
  auto tailDelay = [&](float area) {
    auto ir = roomIR(area,1,0,.2,.55,0);
    for (int i = 0; i < int(ir.size()); ++i)
      if (fabs(ir[i]-bypass[i]) > 1e-6) return i / 2 - first(area,1);
    return -1;
  };
  int studioDelay = tailDelay(16), hallDelay = tailDelay(180);
  assert(studioDelay > 0 && hallDelay > 2 * studioDelay);
  printf("Late onset after first reflection (frames): studio %d, hall %d\n",studioDelay,hallDelay);
  // Isolate wall timing at the same requested physical distance.
  int small = first(10,1.2f/sqrtf(10.f/32)), large = first(40,1.2f/sqrtf(40.f/32)), nearWall = first(10,4);
  printf("Room first arrival frames: small %d, large %d, near wall %d\n",small,large,nearWall);
  assert(nearWall > 0 && nearWall < small && small < large);
  auto hall = roomIR(1260,4.5,.48,0,2.1,0);
  double backWall = 0;
  for (int i = 2*6600; i < 2*7400; ++i) backWall += fabs(hall[i]-bypass[i]);
  assert(backWall > 1e-6);
  for (float rt : {.18f,.55f,1.65f,2.1f}) {
    auto ir = rt > 2 ? roomIR(1260,4.5,0,.22,rt,0) : roomIR(32,1.6,0,.15,rt,0);
    std::vector<double> energy(ir.size()+1);
    for (int i = int(ir.size())-1; i >= 0; --i) {
      double v = ir[i] - bypass[i];
      energy[i] = energy[i+1] + v*v;
    }
    auto crossing = [&](double fraction) {
      return std::find_if(energy.begin(),energy.end(),
        [&](double value) {return value <= energy[0]*fraction;}) - energy.begin();
    };
    double estimate = 2.0 * (crossing(1e-4)-crossing(.1)) / 96000;
    printf("Room decay target %.3f s, estimated %.3f s\n",rt,estimate);
    assert(energy[0] > 0 && fabs(estimate-rt) < .025 + .08*rt);
  }
  BRDSP *dsp = brStart(48000, 24);
  BRPoint points[24]{};
  std::vector<float> pcm(512 * 24, .001f), out(1024);
  auto start = std::chrono::steady_clock::now();
  for (int block = 0; block < 200; block++) {
    for (int i = 0; i < 24; i++) {
      float a = (block + i * 9) * .0174533f;
      points[i] = {cosf(a), sinf(a), .18f, .1f, 0};
    }
    BRControls space{.5f, 1, 0, 0, 1, 1, 1, 1, -6};
    space.area = 16 + block * .75f;
    space.listeningDistance = 1 + .01f * block;
    space.earlyMix = block % 50 == 0 ? 0 : .3f;
    space.lateMix = block % 50 == 0 ? 0 : .1f;
    space.rt60 = .1f + block * .009f;
    brRender(dsp, bank, pcm.data(), points, space,
             out.data());
    for (float value : out)
      assert(std::isfinite(value) && std::abs(value) <= 1);
  }
  printf("24 moving voices, mean %.3f ms per 512-frame block\n",
         std::chrono::duration<double, std::milli>(
             std::chrono::steady_clock::now() - start)
                 .count() /
             200);
  brEnd(dsp);
  brUnload(bank);
}
