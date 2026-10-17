#include <assert.h>
#include <limits.h>
#include <sys/types.h>
#include <unistd.h>
#include "vivid_wav.h"

// Sparse files test the shipping header writer without allocating 25+ GiB.
int main(int argc, char **argv) {
    assert(argc == 2);
    uint64_t lastRIFF = (UINT32_MAX - VIVID_WAV_HEADER_SIZE) & ~UINT64_C(3);
    uint64_t sizes[] = {16, lastRIFF, lastRIFF + 4, UINT64_C(1) << 32,
                        ((uint64_t)UINT32_MAX + 10) * 4};
    for (unsigned i = 0; i < sizeof(sizes) / sizeof(*sizes); i++) {
        char path[PATH_MAX];
        snprintf(path, sizeof(path), "%s/%u.wav", argv[1], i);
        FILE *file = fopen(path, "wb+"); assert(file);
        assert(vivid_wav_header(file, 48000, 1, 0) == 0);
        assert(ftello(file) == VIVID_WAV_HEADER_SIZE);
        float first = 0.25f, last = -0.5f;
        assert(fwrite(&first, sizeof(first), 1, file) == 1);
        assert(fseeko(file, (off_t)(VIVID_WAV_HEADER_SIZE + sizes[i] - 4), SEEK_SET) == 0);
        assert(fwrite(&last, sizeof(last), 1, file) == 1);
        assert(vivid_wav_header(file, 48000, 1, sizes[i]) == 0);
        assert(fflush(file) == 0);
        assert(fclose(file) == 0);
    }
    FILE *file = tmpfile(); assert(file);
    assert(vivid_wav_header(file, 48000, 0, 0) == -1);
    assert(vivid_wav_header(file, 48000, 1, 1) == -1);
    assert(vivid_wav_header(file, 48000, 1, UINT64_MAX - 3) == -1);
    fclose(file);
    int pipes[2]; assert(pipe(pipes) == 0);
    file = fdopen(pipes[1], "wb"); assert(file);
    assert(vivid_wav_header(file, 48000, 1, 0) == -1); // Seek errors propagate.
    fclose(file); close(pipes[0]);
    return 0;
}
