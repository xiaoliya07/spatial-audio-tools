#include "Binaural.h"
#include "Sofa/hrtf/mysofa.h"
#include <cassert>
#include <cmath>
#include <cstdio>
#include <vector>

// Verify packed stereo overlap-add against the measured front FIR itself.
int main(int argc, char **argv) {
  for (int arg = 1; arg < argc; arg++) {
    if (!*argv[arg])
      continue;
    int error = 0, length = 0;
    BRInfo info{};
    BRBank *bank = brLoad(argv[arg], 0, &info, &length);
    assert(bank);
    auto h = mysofa_load(argv[arg], &error);
    assert(h);
    mysofa_tocartesian(h);
    auto tree = mysofa_lookup_init(h);
    float front[] = {1, 0, 0};
    int index = mysofa_lookup(tree, front);
    assert(index >= 0);
    auto dsp = brStart(info.rate, 1);
    BRPoint point{0, 1, 0, 0, 0};
    BRControls config{1, 1, 0, 0, 0, 0, 0};
    std::vector<float> input(512), output(1024);
    double maxError = 0;
    for (int frame = 0; frame < length + 1024; frame += 512) {
      input[511] = frame == 0 ? 1 : 0;
      input[0] = frame == 512 ? -0.25f : 0;
      brRender(dsp, bank, input.data(), &point, config, output.data());
      for (int ear = 0; ear < 2; ear++) {
        int id = index * 2 + ear;
        float delay =
            h->DataDelay.elements
                ? h->DataDelay.values[h->DataDelay.elements == 2 ? ear : id]
                : 0;
        auto sample = [&](int k) {
          return k >= 0 && k < info.taps ? h->DataIR.values[id * info.taps + k]
                                         : 0.f;
        };
        auto fir = [&](int k) {
          k -= int(delay);
          return sample(k) + (delay - int(delay)) * (sample(k - 1) - sample(k));
        };
        for (int i = 0; i < 512; i++) {
          int t = frame + i - 511;
          double expected = fir(t) - 0.25 * fir(t - 1);
          double actual = output[2 * i + ear];
          assert(std::isfinite(actual));
          maxError = std::max(maxError, std::abs(actual - expected));
        }
      }
    }
    printf("FIR %d taps, maximum absolute error %.9g\n", info.taps, maxError);
    assert(maxError < 0.00001);
    brEnd(dsp);
    brUnload(bank);
    mysofa_lookup_free(tree);
    mysofa_free(h);
  }
}
