/* Native channel output ABI of the bundled x86_64 Dolby TrueHD decoder.
 * The GStreamer wrapper only exposes a subset of its speaker masks. */
#include <stdint.h>

enum { CBI_CHANNELS = 16, CBI_MAX_SAMPLES = 160 };

typedef struct {
    void *callback, *context;
    uint32_t requested_mask, presentation, drc, cut, boost, reserved;
} TrueHDCoreConfig;

typedef struct {
    uint32_t channels, reserved;
    size_t stride;
    uint32_t sample_type, padding;
    int32_t **planes;
} TrueHDCoreBuffer;

typedef struct {
    size_t size, capacity, offset;
    unsigned char *payload;
} TrueHDCoreMetadata;

typedef struct {
    uint32_t count, reserved;
    TrueHDCoreBuffer *buffer;
    uint32_t samples, rate_code, mask, flags, objects, padding;
    uint32_t *labels;
    TrueHDCoreMetadata *metadata;
} TrueHDCoreResult;

_Static_assert(sizeof(TrueHDCoreConfig) == 40, "Dolby config ABI");
_Static_assert(sizeof(TrueHDCoreBuffer) == 32, "Dolby buffer ABI");
_Static_assert(sizeof(TrueHDCoreMetadata) == 32, "Dolby metadata ABI");
_Static_assert(sizeof(TrueHDCoreResult) == 56, "Dolby result ABI");

/* Speaker labels used by the core's conventional output configurations.
 * Playback expects the side pair before the rear pair. */
static const uint32_t cbi_speaker_order[] = {1, 2, 4, 8, 0x400, 0x800, 0x10, 0x20};

static int cbi_labels_match_mask(uint32_t mask, const uint32_t labels[CBI_CHANNELS]) {
    uint32_t assigned = 0;
    for (int slot = 0; slot < CBI_CHANNELS; slot++) {
        uint32_t label = labels[slot];
        if ((label & (label - 1)) || (assigned & label)) return 0;
        assigned |= label;
    }
    return assigned == mask;
}

static uint32_t cbi_requested_mask(int channels) {
    switch (channels) {
        case 2: return 0x3;
        case 4: return 0xf;
        case 6: return 0x3f;
        case 8: return 0xc3f;
        case 16: return 0x1fffffff;
        default: return 0;
    }
}

/* This helper runs on little-endian macOS. WAVE channel masks use
 * speaker-bit order, so the rear pair precedes the side pair in 7.1. */
static int cbi_wave_header(FILE *output, uint32_t rate, int channels, int float_pcm, uint32_t bytes) {
    const uint32_t masks[] = {0, 0x3, 0xf, 0x60f, 0x63f};
    uint32_t riff[] = {0x46464952, bytes + 60, 0x45564157, 0x20746d66, 40};
    uint16_t format[] = {0xfffe, (uint16_t)channels};
    uint32_t rates[] = {rate, rate * (uint32_t)channels * 4};
    uint16_t sample[] = {(uint16_t)(channels * 4), 32, 22, 32};
    uint32_t channel_mask = channels == CBI_CHANNELS ? 0 : masks[channels / 2];
    unsigned char subtype[] = {float_pcm ? 3 : 1, 0, 0, 0, 0, 0, 16, 0, 128, 0, 0, 170, 0, 56, 155, 113};
    uint32_t data[] = {0x61746164, bytes};
    return fwrite(riff, sizeof riff, 1, output) == 1 &&
           fwrite(format, sizeof format, 1, output) == 1 &&
           fwrite(rates, sizeof rates, 1, output) == 1 &&
           fwrite(sample, sizeof sample, 1, output) == 1 &&
           fwrite(&channel_mask, sizeof channel_mask, 1, output) == 1 &&
           fwrite(subtype, sizeof subtype, 1, output) == 1 &&
           fwrite(data, sizeof data, 1, output) == 1;
}

/* Dolby TrueHD High-Level Bitstream Description, sections 4.2–4.4. */
static int truehd_major_sync_has_cbi(const unsigned char *header, size_t bytes) {
    if (bytes < 35 || memcmp(header + 4, "\xf8\x72\x6f\xba", 4) != 0 ||
        header[12] != 0xb7 || header[13] != 0x52 ||
        !(header[21] & 0x80) || !(header[29] & 1)) return 0;

    size_t first_unit_bytes = ((header[0] & 15u) * 256u + header[1]) * 2;
    size_t extra_bytes = ((header[30] >> 4) + 1u) * 2;
    if (extra_bytes < 6 || first_unit_bytes < 30 + extra_bytes + 2) return 0;

    unsigned channel_count = (((header[31] & 1u) << 4) | (header[32] >> 4)) + 1;
    unsigned description = ((header[32] & 7u) << 1) | (header[33] >> 7);
    if (channel_count > 16 || (header[32] & 8) || description != 1) return 0;
    if (header[33] & 0x10) return channel_count == 1; // lfe_only

    unsigned assignment = ((header[33] & 7u) << 7) | (header[34] >> 1);
    static const unsigned group_widths[] = {2, 1, 1, 2, 2, 2, 2, 2, 2, 1};
    unsigned assigned_channels = 0;
    for (unsigned group = 0; group < sizeof group_widths / sizeof group_widths[0]; group++)
        if (assignment & (1u << group)) assigned_channels += group_widths[group];
    return assigned_channels == channel_count;
}

static int write_cbi_pcm(FILE *input, FILE *output, const char *root, int channels, int float_pcm, FILE *layout_json, int wave) {
    char path[8192];
    int length = snprintf(path, sizeof path, "%s/Contents/PlugIns/gst-plugins-libs/libdlbthddecobj.dylib", root);
    if (length < 0 || (size_t)length >= sizeof path) return 8;
    void *library = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!library) {
        fprintf(stderr, "ERROR loading TrueHD core: %s\n", dlerror());
        return 8;
    }
    void *(*create)(void) = dlsym(library, "dlb_thd_dec_obj_new");
    int (*set_cfg)(void *, const TrueHDCoreConfig *) = dlsym(library, "dlb_thd_dec_obj_set_cfg");
    int (*open_core)(void *) = dlsym(library, "dlb_thd_dec_obj_open");
    int (*feed)(void *, const void *, size_t) = dlsym(library, "dlb_thd_dec_obj_feed");
    int (*decode)(void *, const void *, TrueHDCoreResult *, int) = dlsym(library, "dlb_thd_dec_obj_decode");
    void (*close_core)(void *) = dlsym(library, "dlb_thd_dec_obj_close");
    void (*unref)(void *) = dlsym(library, "g_object_unref");
    if (!create || !set_cfg || !open_core || !feed || !decode || !close_core || !unref) {
        fprintf(stderr, "ERROR incomplete Dolby TrueHD core interface\n");
        return 8;
    }
    TrueHDCoreConfig config = { .requested_mask = cbi_requested_mask(channels), .presentation = 3, .cut = 100, .boost = 100 };
    void *core = create();
    if (!core || set_cfg(core, &config) || open_core(core)) {
        fprintf(stderr, "ERROR initializing Dolby TrueHD core\n");
        if (core) unref(core);
        return 8;
    }

    int32_t pcm[CBI_MAX_SAMPLES][CBI_CHANNELS];
    int32_t *planes[CBI_CHANNELS];
    for (int channel = 0; channel < CBI_CHANNELS; channel++) planes[channel] = &pcm[0][channel];
    TrueHDCoreBuffer buffer = { .channels = CBI_CHANNELS, .stride = CBI_CHANNELS, .sample_type = 5, .planes = planes };
    unsigned char access_unit[8190];
    uint32_t output_mask = 0, output_rate = 0, output_labels[CBI_CHANNELS];
    int output_slots[CBI_CHANNELS];
    const uint32_t rates[] = {48000, 96000, 192000, 44100, 88200, 176400};
    int status = 0;
    uint64_t pcm_bytes = 0;
    // Native CBI can carry renderer metadata even though its PCM slots have
    // fixed speaker labels. Keep the decoder's descriptor and payload alive
    // across access units, including the delay-line flush.
    unsigned char metadata_payload[4096];
    TrueHDCoreMetadata metadata = { .capacity = sizeof metadata_payload, .payload = metadata_payload };
    uint32_t labels[CBI_CHANNELS] = {0};
    TrueHDCoreResult result = { .buffer = &buffer, .labels = labels, .metadata = &metadata };
    for (;;) {
        size_t count = fread(access_unit, 1, 2, input);
        if (ferror(input) || count == 1) { status = 4; break; }
        if (count) {
            size_t size = ((access_unit[0] & 15u) * 256u + access_unit[1]) * 2;
            if (size < 8 || fread(access_unit + 2, 1, size - 2, input) != size - 2) { status = 4; break; }
            // A conventional output mask can hide a transition to objects:
            // the Dolby core reports the requested speakers in both cases.
            if (memcmp(access_unit + 4, "\xf8\x72\x6f\xba", 4) == 0 &&
                !truehd_major_sync_has_cbi(access_unit, size)) {
                fprintf(stderr, "ERROR TrueHD presentation changed from CBI at decoded frame %llu\n",
                        (unsigned long long)(pcm_bytes / (channels * 4)));
                status = 7;
                break;
            }
            if (feed(core, access_unit, size)) { status = 5; break; }
        }

        result.samples = 0;
        memset(pcm, 0, sizeof pcm);
        if (decode(core, NULL, &result, count == 0)) { status = 5; break; }
        if (result.samples != 0) {
            if (!result.mask || (channels != CBI_CHANNELS && result.objects) ||
                result.samples > CBI_MAX_SAMPLES ||
                result.rate_code >= sizeof rates / sizeof rates[0]) { status = 6; break; }
            uint32_t rate = rates[result.rate_code];
            if (!output_mask) {
                if (channels == CBI_CHANNELS && !cbi_labels_match_mask(result.mask, labels)) { status = 6; break; }
                for (int channel = 0; channel < channels; channel++) {
                    if (channels == CBI_CHANNELS) {
                        output_slots[channel] = channel;
                    } else {
                        int slot = 0;
                        uint32_t expected = channels == 6 && channel >= 4
                            ? cbi_speaker_order[channel + 2] : cbi_speaker_order[channel];
                        if (wave && channels == 8 && channel >= 4)
                            expected = cbi_speaker_order[channel ^ 2];
                        while (slot < CBI_CHANNELS && labels[slot] != expected) slot++;
                        output_slots[channel] = slot;
                    }
                    if (output_slots[channel] == CBI_CHANNELS) status = 6;
                }
                if (status) break;
                const uint32_t header[] = {rate, (uint32_t)channels};
                int header_written = wave ? cbi_wave_header(output, rate, channels, float_pcm, 0)
                                          : fwrite(header, sizeof header, 1, output) == 1;
                if (!header_written) { status = 8; break; }
                output_mask = result.mask;
                output_rate = rate;
                memcpy(output_labels, labels, sizeof labels);
                fprintf(stderr, "CBI mask=%08x slots=", output_mask);
                for (int c = 0; c < channels; c++)
                    fprintf(stderr, "%s%08x", c ? "," : "", labels[output_slots[c]]);
                fputc('\n', stderr);
                if (layout_json) {
                    fprintf(layout_json, "{\"sampleRate\":%u,\"channels\":%d,\"sampleFormat\":\"%s\","
                            "\"decodedSpeakerMask\":%u,\"slotLabels\":[",
                            rate, channels, float_pcm ? "F32LE" : "S32LE", output_mask);
                    for (int channel = 0; channel < channels; channel++)
                        fprintf(layout_json, "%s%u", channel ? "," : "", labels[output_slots[channel]]);
                    fputs("]}\n", layout_json);
                    if (fflush(layout_json)) { status = 8; break; }
                }
            } else if (output_mask != result.mask || output_rate != rate ||
                       memcmp(output_labels, labels, sizeof labels)) {
                status = 6;
                break;
            }
            pcm_bytes += (uint64_t)result.samples * channels * 4;
            if (wave && pcm_bytes > UINT32_MAX - 60) {
                fprintf(stderr, "ERROR TrueHD CBI output exceeds the RIFF WAV size limit\n");
                status = 8;
                break;
            }
            if (channels == CBI_CHANNELS && !float_pcm) {
                if (fwrite(pcm, sizeof pcm[0], result.samples, output) != result.samples) { status = 8; break; }
            } else {
                union { int32_t integer; float real; } samples[CBI_MAX_SAMPLES * CBI_CHANNELS];
                size_t index = 0;
                for (uint32_t frame = 0; frame < result.samples; frame++) {
                    for (int channel = 0; channel < channels; channel++) {
                        int32_t value = pcm[frame][output_slots[channel]];
                        if (float_pcm) samples[index++].real = (float)((double)value / 2147483648.0);
                        else samples[index++].integer = value;
                    }
                }
                if (fwrite(samples, sizeof samples[0], index, output) != index) { status = 8; break; }
            }
        }
        if (!count) break;
    }
    close_core(core);
    unref(core);
    if (!status && wave && output_mask &&
        (fseeko(output, 0, SEEK_SET) || !cbi_wave_header(output, output_rate, channels, float_pcm, (uint32_t)pcm_bytes)))
        status = 8;
    if (!status && (!output_mask || fflush(output))) status = 8;
    if (status == 4) fprintf(stderr, "ERROR incomplete TrueHD access unit\n");
    if (status == 5) fprintf(stderr, "ERROR decoding TrueHD Presentation 3\n");
    if (status == 6) fprintf(stderr, "ERROR unsupported change or object audio in native TrueHD CBI output\n");
    if (status == 8) fprintf(stderr, "ERROR writing native TrueHD CBI PCM\n");
    return status;
}
