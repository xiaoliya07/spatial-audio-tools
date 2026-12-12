/*
 * eac3dec_helper — Dolby Reference Player 解码内核的调用外壳
 *
 * 架构 x86_64（Apple Silicon 上经 Rosetta 2 运行），因为 Dolby 私有
 * 解码库只提供 x86_64 切片。
 *
 * 管线：
 *   E-AC-3 容器输入 (.m4a/.mp4/.mov)
 *     bundled ffmpeg -map 0:a:N -c:a copy -f eac3 pipe:1
 *       → fdsrc ! dlbac3parse enable-metadata=true   ← 开启对象音频（Atmos）元数据
 *       ! dlbaudiodecbin out-ch-config=<N>
 *       ! audioconvert ! audio/x-raw,format=<FMT>,channels=<C>,rate=48000
 *       ! wavenc ! filesink
 *   AC-4 ISO BMFF 输入
 *     filesrc ! qtdemux ! dlbac4parse ! dlbac4dec ...
 *       （保留 sample entry 中的 ac4_dsi 呈现信息）
 *   TrueHD：dlbtruehdparse ! dlbaudiodecbin（按码流启用对象音频渲染）
 *   裸 E-AC-3/AC-3 输入 (.ec3/.eac3/.ac3/.eb3)
 *     filesrc ! dlbac3parse … （同上，无 qtdemux）
 *
 * `enable-metadata=true` 是关键：缺了它 9.1.x 输出只有 5.1 底床，
 * 高度/宽度声道全为静音。
 *
 * 输出协议（stdout）：
 *   progress=<0-100>   周期进度（仅在给出 --progress-total 时）
 *   DONE               成功
 * --stream-pcm: stdout is an 8-byte LE rate/channel header followed by S32LE
 * PCM. Diagnostics go to stderr; no text may be written to stdout.
 * 退出码非 0 表示失败，stderr 携带原因。
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/socket.h>
#include <unistd.h>
#include <mach-o/dyld.h>
#include <libgen.h>
#include <time.h>
#include <math.h>
#include <signal.h>
#include <sys/wait.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <dlfcn.h>
#include <stdatomic.h>
#include "truehd_cbi.h"

/* ---- glib ABI 最小声明（包内不含头文件） ---- */
typedef unsigned int guint;
typedef int gint;
typedef char gchar;
typedef struct { guint domain; gint code; gchar *message; } GError;

enum {
    GST_STATE_CHANGE_FAILURE = 0,
    GST_STATE_NULL = 1, GST_STATE_READY = 2,
    GST_STATE_PAUSED = 3, GST_STATE_PLAYING = 4
};
enum { GST_MESSAGE_EOS = 1 << 0, GST_MESSAGE_ERROR = 1 << 1 };

extern void  gst_init(int *argc, char ***argv);
extern void *gst_bin_get_by_name(void *bin, const gchar *name);
extern size_t gst_buffer_get_size(void *buffer);
extern size_t gst_buffer_extract(void *buffer, size_t offset, void *data, size_t size);
extern void gst_util_set_object_arg(void *object, const gchar *name, const gchar *value);
extern void *gst_parse_launch(const char *pipeline, GError **err);
extern void gst_child_proxy_set(void *object, const gchar *first_property, ...);
extern int   gst_element_set_state(void *elem, int state);
extern void *gst_element_get_bus(void *elem);
extern void *gst_bus_timed_pop_filtered(void *bus, unsigned long long timeout_ns, guint types);
extern const void *gst_message_get_structure(void *msg);
extern int gst_structure_has_name(const void *structure, const char *name);
extern void  gst_message_parse_error(void *msg, GError **err, gchar **debug);
extern void  gst_mini_object_unref(void *obj);
extern void  gst_object_unref(void *obj);

/* ---- 布局表 ---- */
typedef struct {
    const char *name;
    int eval;
    int ch;
    int ac4_cplx_level;
    int ac4_output_config;
} Layout;
static const Layout LAYOUTS[] = {
    {"2.0",   0,  2,  767,  0}, {"3.1",   3,  4,    0, -1}, {"5.1",   7,  6, 1791,  7}, {"7.1",  11,  8,    0, -1},
    {"9.1",  12, 10,    0, -1}, {"5.1.2", 13,  8, 2303, 13}, {"5.1.4", 14, 10, 2815, 14}, {"AC-4 5.1.4", -1, 10, 2815, 14},
    {"7.1.2", 15, 10,    0, -1}, {"7.1.4", 16, 12,    0, -1}, {"7.1.6", 17, 14,    0, -1}, {"9.1.2", 18, 12,    0, -1},
    {"9.1.4", 19, 14,    0, -1}, {"9.1.6", 20, 16,    0, -1},
};
#define NLAYOUTS (int)(sizeof(LAYOUTS) / sizeof(LAYOUTS[0]))

static const char *SYSTEM_DRP_ROOT =
    "/Applications/Dolby/Dolby Reference Player.app";

static void usage(const char *prog) {
    fprintf(stderr,
        "usage: %s [options] <input> <output> <layout>\n"
        "  --dolby-root PATH     手动指定解码内核位置\n"
        "  --ac4                 使用 Dolby AC-4 parser/decoder\n"
        "  --truehd              使用 Dolby TrueHD 解码\n"
        "  --truehd-atmos        解码 TrueHD 对象形式并渲染到扬声器\n"
        "  --truehd-cbi          输出 CBI PCM（布局 native、2.0、3.1、5.1 或 7.1）\n"
        "  --truehd-cbi-wav      写入 WAV；原生布局需同时保存声道标签 JSON\n"
        "  --truehd-cbi-layout PATH  保存 CBI PCM 格式及声道标签 JSON\n"
        "  --truehd-presentation-info  读取所选 TrueHD 音轨起始呈现，输出 cbi 或 other\n"
        "  --truehd-objects-only     只提取元素和元数据，输出参数使用 -\n"
        "  --truehd-object-pcm PATH  同时保存渲染前的 16 路 S32LE PCM\n"
        "  --truehd-object-metadata PATH  保存对象 PCM 帧索引、元数据类型和十六进制载荷\n"
        "  --ac4-pres-index N    AC-4 presentation index (0..512)\n"
        "  --ac4-main-assoc-mode MODE  all / main / associated\n"
        "  --ac4-main-assoc-mix-level N  -32..32\n"
        "  --ac4-de-level N     Dialogue Enhancement (-12..12)\n"
        "  --ac4-ieq-profile PROFILE  disabled / detailed / balanced / warm\n"
        "  --ac4-drc-enabled 0|1 --ac4-out-ref-level N  -31..-7\n"
        "  --ac4-dmx-mode MODE  lo/ro / lt/rt / plII / hp / sp\n"
        "  --ac4-front-speaker-angle N  0..30 (speaker virtualization)\n"
        "  --track N            选择音轨（容器输入，默认 0）\n"
        "  --format FMT         样本格式：S16LE / S24LE / S32LE / F32LE（默认 S32LE）\n"
        "  --progress-total N   预期输出音频字节数，用于进度上报\n"
        "E-AC-3 layouts: 2.0 3.1 5.1 7.1 9.1 5.1.2 5.1.4 7.1.2 7.1.4 7.1.6 9.1.2 9.1.4 9.1.6\n"
        "AC-4 layouts: 2.0 5.1 5.1.2 AC-4 5.1.4\n",
        prog);
}

static int has_suffix(const char *s, const char *suf) {
    size_t ls = strlen(s), lf = strlen(suf);
    if (ls < lf) return 0;
    return strcasecmp(s + ls - lf, suf) == 0;
}

/* Peek without consuming the access unit. */
static int truehd_starts_with_cbi(int fd, int demuxed) {
    unsigned char header[35];
    ssize_t count;
    do {
        count = demuxed ? recv(fd, header, sizeof header, MSG_PEEK | MSG_WAITALL)
                        : pread(fd, header, sizeof header, 0);
    } while (count < 0 && errno == EINTR);
    return count == sizeof header && truehd_major_sync_has_cbi(header, sizeof header);
}

static int is_raw_stream(const char *path, int truehd) {
    if (truehd) return has_suffix(path, ".thd") || has_suffix(path, ".truehd") || has_suffix(path, ".mlp");
    return has_suffix(path, ".ec3") || has_suffix(path, ".eac3") ||
           has_suffix(path, ".ac3") || has_suffix(path, ".eb3") ||
           has_suffix(path, ".mlp") || has_suffix(path, ".thd") || has_suffix(path, ".ac4");
}

/* ---- 内核定位 ---- */
static int root_is_valid(const char *root) {
    char probe[4096];
    struct stat st;
    snprintf(probe, sizeof probe,
             "%s/Contents/Frameworks/GStreamer.framework/Versions/1_16/Resources/lib",
             root);
    return stat(probe, &st) == 0 && S_ISDIR(st.st_mode);
}

/*
 * 内核查找顺序：
 *   1. 命令行 --dolby-root
 *   2. 与本可执行文件同级的 DRPCore（app 内嵌，目标机无 DRP 时走这条）
 *   3. 系统安装的 Dolby Reference Player
 */
static int resolve_dolby_root(char *out, size_t outsz, const char *explicit_root) {
    if (explicit_root) {
        if (!root_is_valid(explicit_root)) return 0;
        snprintf(out, outsz, "%s", explicit_root);
        return 1;
    }
    char exe[4096];
    uint32_t sz = sizeof exe;
    if (_NSGetExecutablePath(exe, &sz) == 0) {
        char resolved[4096];
        if (realpath(exe, resolved)) {
            char candidate[4096];
            snprintf(candidate, sizeof candidate, "%s/DRPCore", dirname(resolved));
            if (root_is_valid(candidate)) {
                snprintf(out, outsz, "%s", candidate);
                return 1;
            }
        }
    }
    if (root_is_valid(SYSTEM_DRP_ROOT)) {
        snprintf(out, outsz, "%s", SYSTEM_DRP_ROOT);
        return 1;
    }
    return 0;
}

static void sleep_ms(long ms) {
    struct timespec ts;
    ts.tv_sec = ms / 1000;
    ts.tv_nsec = (ms % 1000) * 1000000L;
    nanosleep(&ts, NULL);
}

static unsigned long long file_size(const char *path) {
    struct stat st;
    if (stat(path, &st) != 0) return 0;
    if (!S_ISREG(st.st_mode)) return 0;
    return (unsigned long long)st.st_size;
}

static void format_decoder_tail(char *buffer, size_t capacity, const char *decoder,
                                int ac4, int decoder_eval, int ac4_output_config,
                                const char *ac4_properties,
                                const char *format, int channels, const char *output,
                                int stream_pcm, int pcm_fd) {
    if (ac4 && stream_pcm) {
        snprintf(buffer, capacity, decoder, decoder_eval, ac4_output_config, ac4_properties,
                 format, channels, pcm_fd);
    } else if (ac4) {
        snprintf(buffer, capacity, decoder, decoder_eval, ac4_output_config, ac4_properties,
                 format, channels, output);
    } else if (stream_pcm) {
        snprintf(buffer, capacity, decoder, decoder_eval, format, channels, pcm_fd);
    } else {
        snprintf(buffer, capacity, decoder, decoder_eval, format, channels, output);
    }
}

/* OAR emits GStreamer speaker order. The playback protocol uses Dolby
 * order, with side surrounds before rear surrounds, wides before heights,
 * and top middle before top rear. */
static void truehd_atmos_mix_matrix(char *matrix, int layout, int channels) {
    int order[16];
    for (int channel = 0; channel < channels; channel++) order[channel] = channel;
    if (layout >= 11 && layout != 13 && layout != 14) {
        order[4] = 6; order[5] = 7; order[6] = 4; order[7] = 5;
    }
    int wide = layout == 12 || layout >= 18;
    if (wide) {
        order[8] = channels - 2;
        order[9] = channels - 1;
        for (int channel = 10; channel < channels; channel++) order[channel] = channel - 2;
    }
    if (layout == 17 || layout == 20) {
        int top = wide ? 10 : 8;
        order[top + 2] = top + 4 - 2 * wide;
        order[top + 3] = top + 5 - 2 * wide;
        order[top + 4] = top + 2 - 2 * wide;
        order[top + 5] = top + 3 - 2 * wide;
    }
    *matrix++ = '<';
    for (int output = 0; output < channels; output++) {
        if (output) *matrix++ = ',';
        *matrix++ = '<';
        for (int input = 0; input < channels; input++) {
            if (input) *matrix++ = ',';
            memcpy(matrix, "(float)", 7);
            matrix += 7;
            *matrix++ = order[output] == input ? '1' : '0';
        }
        *matrix++ = '>';
    }
    *matrix++ = '>';
    *matrix = '\0';
}

/* ABI of DlbObjectAudioMeta in the bundled Dolby GStreamer runtime. */
typedef struct {
    unsigned int flags;
    const void *info;
    const unsigned char *payload;
    size_t size, offset, type;
} TrueHDObjectMeta;

typedef struct {
    FILE *file;
    const TrueHDObjectMeta *(*iterate)(void *, void **);
    unsigned long long frame;
    unsigned long long records;
    int failed;
} TrueHDMetadataCapture;

static void capture_truehd_metadata(void *element, void *buffer, void *user_data) {
    (void)element;
    TrueHDMetadataCapture *capture = user_data;
    void *state = NULL;
    const TrueHDObjectMeta *meta;
    size_t bytes = gst_buffer_get_size(buffer);
    size_t frames = bytes / (16 * 4);
    if (bytes % (16 * 4)) capture->failed = 1;
    while (!capture->failed && (meta = capture->iterate(buffer, &state))) {
        if (meta->offset >= frames || !meta->payload || !meta->size ||
            fprintf(capture->file, "%llu %zu ", capture->frame + meta->offset, meta->type) < 0) {
            capture->failed = 1;
            break;
        }
        for (size_t index = 0; index < meta->size; index++) {
            if (fprintf(capture->file, "%02x", meta->payload[index]) < 0) {
                capture->failed = 1;
                break;
            }
        }
        if (fputc('\n', capture->file) == EOF) capture->failed = 1;
        capture->records++;
    }
    capture->frame += frames;
}

static void check_truehd_cbi_access_unit(void *element, void *buffer, void *user_data) {
    (void)element;
    atomic_int *changed = user_data;
    unsigned char header[35];
    size_t bytes = gst_buffer_extract(buffer, 0, header, sizeof header);
    if (bytes >= 8 && memcmp(header + 4, "\xf8\x72\x6f\xba", 4) == 0 &&
        !truehd_major_sync_has_cbi(header, bytes))
        atomic_store(changed, 1);
}

static int parse_int(const char *text, int *value) {
    if (!text || !*text) return 0;
    char *end = NULL;
    errno = 0;
    long parsed = strtol(text, &end, 10);
    if (errno || !end || *end || parsed < -2147483647L - 1 || parsed > 2147483647L) return 0;
    *value = (int)parsed;
    return 1;
}

static int in_range(int value, int minimum, int maximum) {
    return value >= minimum && value <= maximum;
}

static int write_all(int fd, const void *data, size_t size) {
    const unsigned char *cursor = data;
    while (size > 0) {
        ssize_t written = write(fd, cursor, size);
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) return 0;
        cursor += written;
        size -= (size_t)written;
    }
    return 1;
}

static int drain_pcm_pipe(int fd, unsigned long long *bytes, int wait_for_eof) {
    unsigned char buffer[65536];
    for (;;) {
        ssize_t count = read(fd, buffer, sizeof buffer);
        if (count > 0) {
            *bytes += (unsigned long long)count;
            if (!write_all(STDOUT_FILENO, buffer, (size_t)count)) return 0;
            continue;
        }
        if (count == 0) return 1;
        if (errno == EINTR) continue;
        if (errno == EAGAIN || errno == EWOULDBLOCK) {
            if (!wait_for_eof) return 1;
            sleep_ms(1);
            continue;
        }
        return 0;
    }
}

/* Non-AC-4 containers are demuxed by the bundled FFmpeg. The legacy qtdemux
 * can generate corrupt PTS after 14.848s in valid E-AC-3 M4A files (see docs). */
static volatile sig_atomic_t demux_pid = -1;
static char object_pcm_temp[4096];
static volatile sig_atomic_t object_pcm_pending = 0;
static char metadata_temp[4096];
static volatile sig_atomic_t metadata_pending = 0;
static void stop_demux(int sig) {
    if (demux_pid > 0) kill((pid_t)demux_pid, SIGTERM);
    if (object_pcm_pending) unlink(object_pcm_temp);
    if (metadata_pending) unlink(metadata_temp);
    _exit(128 + sig);
}

int main(int argc, char **argv) {
    const char *explicit_root = NULL;
    const char *input = NULL, *output = NULL, *layout_name = NULL;
    const char *format = "S32LE";
    int truehd_cbi = 0, truehd_cbi_wave = 0;
    const char *cbi_layout_json = NULL;
    const char *object_pcm = NULL, *object_metadata = NULL;
    TrueHDMetadataCapture capture = {0};
    int track = 0;
    int stream_pcm = 0;
    int ac4 = 0, truehd = 0, truehd_presentation = 0;
    int stdin_eac3 = 0, objects_only = 0, presentation_info = 0;
    int ac4_pres_index = 0, ac4_mix_level = 0, ac4_de_level = 0;
    int ac4_drc_enabled = 1, ac4_out_ref_level = -31, ac4_front_angle = 10;
    double truehd_object_duration = 0;
    const char *ac4_main_assoc_mode = "all";
    const char *ac4_ieq_profile = "disabled";
    const char *ac4_dmx_mode = "lo/ro";
    unsigned long long progress_total = 0;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--stdin-eac3") == 0) {
            stdin_eac3 = 1;
        } else if (strcmp(argv[i], "--ac4") == 0) {
            ac4 = 1;
        } else if (strcmp(argv[i], "--truehd") == 0) {
            truehd = 1;
        } else if (strcmp(argv[i], "--truehd-atmos") == 0) {
            truehd = 1;
            truehd_presentation = 16;
        } else if (strcmp(argv[i], "--truehd-cbi") == 0) {
            truehd = truehd_cbi = 1;
        } else if (strcmp(argv[i], "--truehd-cbi-wav") == 0) {
            truehd = truehd_cbi = truehd_cbi_wave = 1;
        } else if (strcmp(argv[i], "--truehd-cbi-layout") == 0 && i + 1 < argc) {
            cbi_layout_json = argv[++i];
        } else if (strcmp(argv[i], "--truehd-presentation-info") == 0) {
            truehd = presentation_info = 1;
        } else if (strcmp(argv[i], "--truehd-objects-only") == 0) {
            objects_only = 1;
        } else if (strcmp(argv[i], "--truehd-object-pcm") == 0 && i + 1 < argc) {
            object_pcm = argv[++i];
        } else if (strcmp(argv[i], "--truehd-object-metadata") == 0 && i + 1 < argc) {
            object_metadata = argv[++i];
        } else if (strcmp(argv[i], "--truehd-object-duration") == 0 && i + 1 < argc) {
            char *end = NULL;
            truehd_object_duration = strtod(argv[++i], &end);
            if (!end || *end || !isfinite(truehd_object_duration) || truehd_object_duration <= 0) {
                fprintf(stderr, "ERROR invalid TrueHD object duration\n"); return 2;
            }
        } else if (strcmp(argv[i], "--ac4-pres-index") == 0 && i + 1 < argc) {
            if (!parse_int(argv[++i], &ac4_pres_index)) { fprintf(stderr, "ERROR invalid AC-4 presentation index\n"); return 2; }
        } else if (strcmp(argv[i], "--ac4-main-assoc-mode") == 0 && i + 1 < argc) {
            ac4_main_assoc_mode = argv[++i];
        } else if (strcmp(argv[i], "--ac4-main-assoc-mix-level") == 0 && i + 1 < argc) {
            if (!parse_int(argv[++i], &ac4_mix_level)) { fprintf(stderr, "ERROR invalid AC-4 Main/Associated mix level\n"); return 2; }
        } else if (strcmp(argv[i], "--ac4-de-level") == 0 && i + 1 < argc) {
            if (!parse_int(argv[++i], &ac4_de_level)) { fprintf(stderr, "ERROR invalid AC-4 Dialogue Enhancement level\n"); return 2; }
        } else if (strcmp(argv[i], "--ac4-ieq-profile") == 0 && i + 1 < argc) {
            ac4_ieq_profile = argv[++i];
        } else if (strcmp(argv[i], "--ac4-drc-enabled") == 0 && i + 1 < argc) {
            if (!parse_int(argv[++i], &ac4_drc_enabled)) { fprintf(stderr, "ERROR invalid AC-4 DRC flag\n"); return 2; }
        } else if (strcmp(argv[i], "--ac4-out-ref-level") == 0 && i + 1 < argc) {
            if (!parse_int(argv[++i], &ac4_out_ref_level)) { fprintf(stderr, "ERROR invalid AC-4 reference level\n"); return 2; }
        } else if (strcmp(argv[i], "--ac4-dmx-mode") == 0 && i + 1 < argc) {
            ac4_dmx_mode = argv[++i];
        } else if (strcmp(argv[i], "--ac4-front-speaker-angle") == 0 && i + 1 < argc) {
            if (!parse_int(argv[++i], &ac4_front_angle)) { fprintf(stderr, "ERROR invalid AC-4 speaker angle\n"); return 2; }
        } else if (strcmp(argv[i], "--stream-pcm") == 0) {
            stream_pcm = 1;
        } else if (strcmp(argv[i], "--dolby-root") == 0 && i + 1 < argc) {
            explicit_root = argv[++i];
        } else if (strcmp(argv[i], "--track") == 0 && i + 1 < argc) {
            track = atoi(argv[++i]);
            if (track < 0) track = 0;
        } else if (strcmp(argv[i], "--format") == 0 && i + 1 < argc) {
            format = argv[++i];
        } else if (strcmp(argv[i], "--progress-total") == 0 && i + 1 < argc) {
            progress_total = strtoull(argv[++i], NULL, 10);
        } else if (strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "--help") == 0) {
            usage(argv[0]); return 0;
        } else if (!input) input = argv[i];
        else if (!output) output = argv[i];
        else if (!layout_name) layout_name = argv[i];
        else { usage(argv[0]); return 2; }
    }
    if (!input || !output || !layout_name) { usage(argv[0]); return 2; }

    if (truehd_cbi_wave && strcmp(layout_name, "native") == 0 && !cbi_layout_json) {
        fprintf(stderr, "ERROR native TrueHD CBI WAV requires --truehd-cbi-layout PATH\n");
        return 2;
    }
    if (cbi_layout_json && (!truehd_cbi || !strcmp(cbi_layout_json, "-") ||
                            !strcmp(cbi_layout_json, input) || !strcmp(cbi_layout_json, output))) {
        fprintf(stderr, "ERROR --truehd-cbi-layout requires --truehd-cbi and a separate file path\n");
        return 2;
    }

    if (truehd_cbi && (truehd_presentation || object_pcm || object_metadata || stream_pcm ||
                       (strcmp(format, "S32LE") && strcmp(format, "F32LE")))) {
        fprintf(stderr, "ERROR usage: --truehd-cbi [--format S32LE|F32LE] INPUT OUTPUT|- LAYOUT\n");
        return 2;
    }

    if (truehd && (ac4 || stdin_eac3)) {
        fprintf(stderr, "ERROR --truehd cannot be combined with --ac4 or --stdin-eac3\n");
        return 2;
    }

    if (presentation_info && (truehd_cbi || object_pcm || object_metadata || stream_pcm ||
                              strcmp(output, "-"))) {
        fprintf(stderr, "ERROR usage: --truehd-presentation-info [--track N] INPUT - 2.0\n");
        return 2;
    }
    if (objects_only && (!object_pcm || truehd_presentation != 16 || stream_pcm || strcmp(output, "-"))) {
        fprintf(stderr, "ERROR --truehd-objects-only requires --truehd-atmos --truehd-object-pcm PATH INPUT - LAYOUT\n");
        return 2;
    }
    if (truehd_object_duration > 0 && !objects_only) {
        fprintf(stderr, "ERROR --truehd-object-duration requires --truehd-objects-only\n");
        return 2;
    }
    if (object_pcm && (truehd_presentation != 16 || strcmp(object_pcm, "-") == 0 ||
                       strcmp(object_pcm, input) == 0 || strcmp(object_pcm, output) == 0)) {
        fprintf(stderr, "ERROR --truehd-object-pcm requires --truehd-atmos and a separate file path\n");
        return 2;
    }
    if (object_metadata && (!object_pcm || strcmp(object_metadata, "-") == 0 ||
                            strcmp(object_metadata, object_pcm) == 0 ||
                            strcmp(object_metadata, input) == 0 || strcmp(object_metadata, output) == 0)) {
        fprintf(stderr, "ERROR object metadata requires --truehd-object-pcm and a separate file path\n");
        return 2;
    }
    /* Do not interpolate caller-provided enum strings into a GStreamer pipeline. */
    if (ac4 && (!in_range(ac4_pres_index, 0, 512) ||
                !in_range(ac4_mix_level, -32, 32) || !in_range(ac4_de_level, -12, 12) ||
                (ac4_drc_enabled != 0 && ac4_drc_enabled != 1) ||
                !in_range(ac4_out_ref_level, -31, -7) || !in_range(ac4_front_angle, 0, 30))) {
        fprintf(stderr, "ERROR AC-4 option outside supported range\n");
        return 2;
    }
    if (ac4 && strcmp(ac4_main_assoc_mode, "all") != 0 &&
        strcmp(ac4_main_assoc_mode, "main") != 0 && strcmp(ac4_main_assoc_mode, "associated") != 0) {
        fprintf(stderr, "ERROR unsupported AC-4 Main/Associated mode\n");
        return 2;
    }
    if (ac4 && strcmp(ac4_ieq_profile, "disabled") != 0 && strcmp(ac4_ieq_profile, "detailed") != 0 &&
        strcmp(ac4_ieq_profile, "balanced") != 0 && strcmp(ac4_ieq_profile, "warm") != 0) {
        fprintf(stderr, "ERROR unsupported AC-4 Intelligent EQ profile\n");
        return 2;
    }
    if (ac4 && strcmp(ac4_dmx_mode, "lo/ro") != 0 && strcmp(ac4_dmx_mode, "lt/rt") != 0 &&
        strcmp(ac4_dmx_mode, "plII") != 0 && strcmp(ac4_dmx_mode, "hp") != 0 && strcmp(ac4_dmx_mode, "sp") != 0) {
        fprintf(stderr, "ERROR unsupported AC-4 downmix mode\n");
        return 2;
    }

    /* 格式白名单：只接受内核实际支持的三种 */
    if (strcmp(format, "S16LE") != 0 && strcmp(format, "S24LE") != 0 &&
        strcmp(format, "S32LE") != 0 && strcmp(format, "F32LE") != 0) {
        fprintf(stderr, "ERROR unsupported format: %s\n", format);
        return 2;
    }

    char dolby_root[4096];
    if (!resolve_dolby_root(dolby_root, sizeof dolby_root, explicit_root)) {
        fprintf(stderr,
                "ERROR no Dolby decode core found. Expected DRPCore next to "
                "the helper, or pass --dolby-root PATH.\n");
        return 7;
    }

    int eval = -1, ac4_cplx_level = 0, ac4_output_config = -1, channels = -1;
    for (int i = 0; i < NLAYOUTS; i++)
        if (strcmp(LAYOUTS[i].name, layout_name) == 0) {
            eval = LAYOUTS[i].eval;
            ac4_cplx_level = LAYOUTS[i].ac4_cplx_level;
            ac4_output_config = LAYOUTS[i].ac4_output_config;
            channels = LAYOUTS[i].ch;
            break;
        }
    if (truehd_cbi) {
        if (strcmp(layout_name, "native") == 0) channels = CBI_CHANNELS;
        else if (eval != 0 && eval != 3 && eval != 7 && eval != 11) {
            fprintf(stderr, "ERROR unsupported TrueHD CBI output layout: %s\n", layout_name);
            return 2;
        }
    }
    if (!truehd_cbi && eval < 0 && (!ac4 || ac4_cplx_level == 0)) {
        fprintf(stderr, "ERROR unknown layout: %s\n", layout_name);
        return 2;
    }
    if (ac4 && (ac4_cplx_level == 0 || ac4_output_config < 0)) {
        fprintf(stderr, "ERROR AC-4 decoder does not support layout: %s\n", layout_name);
        return 2;
    }

    char ac4_properties[1024] = "";
    if (ac4) {
        snprintf(ac4_properties, sizeof ac4_properties,
                 "pres-index=%d main-assoc-mode=%s main-assoc-mix-level=%d de-level=%d "
                 "ieq-profile=%s drc-enabled=%s out-ref-level=%d dmx-mode=%s front-speaker-angle=%d",
                 ac4_pres_index, ac4_main_assoc_mode, ac4_mix_level, ac4_de_level,
                 ac4_ieq_profile, ac4_drc_enabled ? "true" : "false", ac4_out_ref_level,
                 ac4_dmx_mode, ac4_front_angle);
    }

    char lib[4096], plugins[8192], scanner[4096], registry[4096];
    snprintf(lib, sizeof lib,
             "%s/Contents/Frameworks/GStreamer.framework/Versions/1_16/Resources/lib",
             dolby_root);
    snprintf(plugins, sizeof plugins,
             "%s/Contents/PlugIns/gst-plugins:%s/Contents/PlugIns/gst-plugins-libs:%s/gstreamer-1.0",
             dolby_root, dolby_root, lib);
    snprintf(scanner, sizeof scanner,
             "%s/Contents/Frameworks/GStreamer.framework/Versions/1_16/Resources/libexec/gst-plugin-scanner",
             dolby_root);

    const char *tmp = getenv("TMPDIR");
    if (!tmp || !*tmp) tmp = "/tmp";
    snprintf(registry, sizeof registry, "%s/%s-registry.bin", tmp, ac4 ? "ac4dec" : "eac3dec");

    setenv("GST_PLUGIN_PATH_1_0", plugins, 1);
    setenv("GST_PLUGIN_SYSTEM_PATH_1_0", "", 1);
    setenv("GST_PLUGIN_SCANNER_1_0", scanner, 1);
    setenv("GST_REGISTRY_1_0", registry, 1);
    setenv("GST_REGISTRY_UPDATE", "yes", 1);
    setenv("ORC_CODE", "backup", 1);   /* 规避 noexec 挂载下的 ORC JIT 限制 */
    setenv("TMPDIR", tmp, 1);

    gst_init(&argc, &argv);

    char pipeline[16384], truehd_decoder[4096];
    if (truehd && !truehd_presentation)
        truehd_presentation = channels <= 2 ? 2 : channels <= 6 ? 6 : 8;
    const char *decoder = ac4
        ? "dlbac4parse ! dlbac4dec ajoc-core-enabled=true out-cplx-level=%d out-ch-config=%d %s ! "
          "audioconvert ! audio/x-raw,format=%s,channels=%d,rate=48000 ! "
          "wavenc ! filesink location=\"%s\""
        : "dlbac3parse enable-metadata=true ! dlbaudiodecbin out-ch-config=%d ! "
          "audioconvert ! audio/x-raw,format=%s,channels=%d,rate=48000 ! "
          "wavenc ! filesink location=\"%s\"";
    if (truehd) {
        const char *output_chain = stream_pcm
            ? "audioconvert ! audioresample ! "
              "audio/x-raw,format=%s,channels=%d,rate=48000,layout=interleaved ! fdsink fd=%d sync=false"
            : "audioconvert ! audio/x-raw,format=%s,channels=%d ! wavenc ! filesink name=truehd_output";
        // The decoder consumes individual access units. With the parser's
        // default major-sync alignment it receives several units per buffer.
        if (objects_only) {
            snprintf(truehd_decoder, sizeof truehd_decoder,
                     "dlbtruehdparse align-major-sync=false enable-metadata=true ! "
                     "dlbtruehddec presentation=16 out-ch-config=21 ! %sfilesink name=object_pcm sync=false",
                     object_metadata ? "identity name=metadata_probe signal-handoffs=true ! " : "");
        } else if (truehd_presentation == 16) {
            char matrix[16 * (16 * 9 + 3) + 3];
            truehd_atmos_mix_matrix(matrix, eval, channels);
            snprintf(truehd_decoder, sizeof truehd_decoder,
                     "dlbtruehdparse align-major-sync=false enable-metadata=true ! "
                     "identity name=truehd_access_units signal-handoffs=false ! "
                     "dlbtruehddec presentation=16 out-ch-config=21 ! %s%sdlboar out-ch-config=%%d ! "
                     "audioconvert name=truehd_channel_order mix-matrix=\"%s\" ! audio/x-raw,channel-mask=(bitmask)0 ! %s",
                     object_metadata ? "identity name=metadata_probe signal-handoffs=true ! " : "",
                     object_pcm ? "tee name=objects ! queue ! filesink name=object_pcm objects. ! queue ! " : "",
                     matrix, output_chain);
        } else {
            snprintf(truehd_decoder, sizeof truehd_decoder,
                     "dlbtruehdparse align-major-sync=false enable-metadata=true ! "
                     "dlbaudiodecbin truehddec-presentation=%d out-ch-config=%%d ! %s",
                     truehd_presentation, output_chain);
        }
        decoder = truehd_decoder;
    }
    int decoder_eval = ac4 ? ac4_cplx_level : eval;
    int pcm_pipe[2] = {-1, -1};
    unsigned long long pcm_bytes = 0;

    if (stream_pcm) {
        if (!truehd) decoder = ac4
            ? "dlbac4parse ! dlbac4dec ajoc-core-enabled=true out-cplx-level=%d out-ch-config=%d %s ! "
              "audioconvert ! audio/x-raw,format=%s,channels=%d,rate=48000,layout=interleaved ! fdsink fd=%d sync=false"
            : "dlbac3parse enable-metadata=true ! dlbaudiodecbin out-ch-config=%d ! "
              "audioconvert ! audio/x-raw,format=%s,channels=%d,rate=48000,layout=interleaved ! fdsink fd=%d sync=false";
        if (pipe(pcm_pipe) != 0) {
            perror("PCM pipe");
            return 8;
        }
        int flags = fcntl(pcm_pipe[0], F_GETFL, 0);
        int read_descriptor_flags = fcntl(pcm_pipe[0], F_GETFD, 0);
        int write_descriptor_flags = fcntl(pcm_pipe[1], F_GETFD, 0);
        if (flags < 0 || read_descriptor_flags < 0 || write_descriptor_flags < 0 ||
            fcntl(pcm_pipe[0], F_SETFL, flags | O_NONBLOCK) != 0 ||
            fcntl(pcm_pipe[0], F_SETFD, read_descriptor_flags | FD_CLOEXEC) != 0 ||
            fcntl(pcm_pipe[1], F_SETFD, write_descriptor_flags | FD_CLOEXEC) != 0) {
            perror("PCM pipe nonblocking mode");
            close(pcm_pipe[0]); close(pcm_pipe[1]);
            return 8;
        }
    }
    int input_fd = -1;
    if (stdin_eac3) {
        char tail[8192];
        format_decoder_tail(tail, sizeof tail, decoder, ac4, decoder_eval,
                            ac4_output_config, ac4_properties, format, channels, output,
                            stream_pcm, pcm_pipe[1]);
        snprintf(pipeline, sizeof pipeline, "fdsrc fd=0 ! %s", tail);
    } else if (is_raw_stream(input, truehd)) {
        char tail[8192];
        format_decoder_tail(tail, sizeof tail, decoder, ac4, decoder_eval,
                            ac4_output_config, ac4_properties, format, channels, output,
                            stream_pcm, pcm_pipe[1]);
        if (truehd) {
            input_fd = open(input, O_RDONLY | O_CLOEXEC);
            if (input_fd < 0) { perror(input); return 8; }
            snprintf(pipeline, sizeof pipeline, "fdsrc fd=%d ! %s", input_fd, tail);
        } else {
            snprintf(pipeline, sizeof pipeline, "filesrc location=\"%s\" ! %s", input, tail);
        }
    } else if (ac4) {
        char tail[8192];
        format_decoder_tail(tail, sizeof tail, decoder, ac4, decoder_eval,
                            ac4_output_config, ac4_properties, format, channels, output,
                            stream_pcm, pcm_pipe[1]);
        /* qtdemux drops dac4 from its caps in this runtime; the decoder sees
         * framed AC-4 packets but not the sample-entry presentation config. */
        snprintf(pipeline, sizeof pipeline,
                 "filesrc location=\"%s\" ! qtdemux ! %s", input, tail);
    } else {
        char executable[4096], ffmpeg[8192], track_map[32];
        uint32_t executable_size = sizeof executable;
        if (_NSGetExecutablePath(executable, &executable_size) != 0) {
            fprintf(stderr, "[ERROR] Cannot locate bundled FFmpeg\n");
            return 8;
        }
        snprintf(ffmpeg, sizeof ffmpeg, "%s/OpenJOC/ffmpeg", dirname(executable));
        if (access(ffmpeg, X_OK) != 0) {
            fprintf(stderr, "[ERROR] Bundled FFmpeg missing: %s\n", ffmpeg);
            return 8;
        }
        int descriptors[2];
        // A stream socket lets the Atmos route inspect the demuxed major sync
        // while leaving all compressed bytes available to the selected decoder.
        int peek_truehd = presentation_info || (truehd_presentation == 16 && !object_pcm);
        int opened = peek_truehd ? socketpair(AF_UNIX, SOCK_STREAM, 0, descriptors) : pipe(descriptors);
        if (opened != 0) { perror("demux descriptors"); return 8; }
        snprintf(track_map, sizeof track_map, "0:a:%d", track);
        signal(SIGTERM, stop_demux);
        signal(SIGINT, stop_demux);
        pid_t child = fork();
        if (child == 0) {
            dup2(descriptors[1], STDOUT_FILENO);
            close(descriptors[0]); close(descriptors[1]);
            if (presentation_info) {
                execl(ffmpeg, ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error",
                      "-i", input, "-map", track_map, "-c:a", "copy", "-frames:a", "1",
                      "-f", "truehd", "pipe:1", (char *)NULL);
                _exit(127);
            }
            if (truehd_object_duration > 0) {
                char duration[32];
                snprintf(duration, sizeof duration, "%.3f", truehd_object_duration);
                execl(ffmpeg, ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error",
                      "-i", input, "-map", track_map, "-c:a", "copy", "-t", duration,
                      "-f", truehd ? "truehd" : ac4 ? "ac4" : "eac3", "pipe:1", (char *)NULL);
            } else {
                execl(ffmpeg, ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error",
                      "-i", input, "-map", track_map, "-c:a", "copy",
                      "-f", truehd ? "truehd" : ac4 ? "ac4" : "eac3", "pipe:1", (char *)NULL);
            }
            _exit(127);
        }
        close(descriptors[1]);
        if (child < 0) { close(descriptors[0]); perror("demux fork"); return 8; }
        demux_pid = child;
        input_fd = descriptors[0];
        fprintf(stderr, "[INFO] FFmpeg extracting %s without re-encoding; Dolby decoding PCM\n",
                truehd ? "TrueHD" : ac4 ? "AC-4" : "E-AC-3");
        char tail[8192];
        format_decoder_tail(tail, sizeof tail, decoder, ac4, decoder_eval,
                            ac4_output_config, ac4_properties, format, channels, output,
                            stream_pcm, pcm_pipe[1]);
        snprintf(pipeline, sizeof pipeline, "fdsrc fd=%d ! %s", input_fd, tail);
    }

    if (presentation_info) {
        int cbi = truehd_starts_with_cbi(input_fd, demux_pid > 0);
        if (demux_pid > 0) {
            // A single access unit fits in the demux socket. Wait for the
            // selected track to be validated before publishing the result.
            int status;
            pid_t waited;
            do { waited = waitpid((pid_t)demux_pid, &status, 0); } while (waited < 0 && errno == EINTR);
            close(input_fd);
            if (waited < 0 || !WIFEXITED(status) || WEXITSTATUS(status)) return 8;
        } else {
            close(input_fd);
        }
        puts(cbi ? "cbi" : "other");
        return 0;
    }

    int auto_cbi = truehd_presentation == 16 && !object_pcm &&
                   truehd_starts_with_cbi(input_fd, demux_pid > 0);
    int cbi_height_render = auto_cbi && eval == 16;
    if (auto_cbi && !cbi_height_render && eval != 0 && eval != 3 && eval != 7 && eval != 11) {
        fprintf(stderr, "ERROR TrueHD CBI playback supports 2.0, 3.1, 5.1, 7.1 and 7.1.4; select one of these layouts\n");
        stop_demux(6);
    }
    if (auto_cbi && strcmp(format, "S32LE") && strcmp(format, "F32LE")) {
        fprintf(stderr, "ERROR TrueHD CBI output requires S32LE or F32LE\n");
        stop_demux(6);
    }
    if (truehd_cbi || (auto_cbi && !cbi_height_render)) {
        if (auto_cbi && stream_pcm) {
            close(pcm_pipe[0]);
            close(pcm_pipe[1]);
        }
        int wave = truehd_cbi_wave || (auto_cbi && !stream_pcm);
        if (wave && strcmp(output, "-") == 0) {
            fprintf(stderr, "ERROR TrueHD CBI WAV output requires a file path\n");
            stop_demux(2);
        }
        FILE *source = fdopen(input_fd, "rb");
        int to_stdout = strcmp(output, "-") == 0;
        FILE *sink = to_stdout ? stdout : fopen(output, "wbx");
        FILE *layout_json = cbi_layout_json ? fopen(cbi_layout_json, "wx") : NULL;
        int status = 8;
        if (!source) perror(input);
        if (!sink) perror(output);
        if (cbi_layout_json && !layout_json) perror(cbi_layout_json);
        if (source && sink && (!cbi_layout_json || layout_json))
            status = write_cbi_pcm(source, sink, dolby_root, channels, strcmp(format, "F32LE") == 0, layout_json, wave);
        if (source) fclose(source);
        else close(input_fd);
        if (demux_pid > 0) {
            if (status) kill((pid_t)demux_pid, SIGTERM);
            int child_status;
            pid_t waited;
            do { waited = waitpid((pid_t)demux_pid, &child_status, 0); } while (waited < 0 && errno == EINTR);
            demux_pid = -1;
            if (waited < 0 || !WIFEXITED(child_status) || WEXITSTATUS(child_status)) status = 8;
        }
        int created_layout = layout_json != NULL;
        int created_pcm = !to_stdout && sink != NULL;
        if (created_layout && fclose(layout_json)) status = 8;
        if (created_pcm && fclose(sink)) status = 8;
        if (status) {
            if (created_layout) unlink(cbi_layout_json);
            if (created_pcm) unlink(output);
        }
        if (wave) puts(status == 0 ? "DONE" : "ERROR");
        return status;
    }

    if (stream_pcm) {
        const int header[2] = {48000, channels};
        if (fwrite(header, sizeof header, 1, stdout) != 1 || fflush(stdout)) stop_demux(9);
    }

    GError *err = NULL;
    void *pipe = gst_parse_launch(pipeline, &err);
    if (!pipe || err) {
        fprintf(stderr, "ERROR pipeline construction failed: %s\n",
                err && err->message ? err->message : "unknown");
        stop_demux(3);
    }

    atomic_int cbi_presentation_changed = 0;
    if (cbi_height_render) {
        void *access_units = gst_bin_get_by_name(pipe, "truehd_access_units");
        void *channel_order = gst_bin_get_by_name(pipe, "truehd_channel_order");
        unsigned long (*connect_signal)(void *, const char *, void (*)(void *, void *, void *),
                                        void *, void *, unsigned int) = dlsym(RTLD_DEFAULT, "g_signal_connect_data");
        if (!access_units || !channel_order || !connect_signal ||
            !connect_signal(access_units, "handoff", check_truehd_cbi_access_unit,
                            &cbi_presentation_changed, NULL, 0))
            stop_demux(8);
        gst_child_proxy_set(pipe, "truehd_access_units::signal-handoffs", 1, NULL);
        // The CBI renderer already outputs sides before rears in 7.1.4.
        char matrix[16 * (16 * 9 + 3) + 3];
        truehd_atmos_mix_matrix(matrix, 0, channels);
        gst_util_set_object_arg(channel_order, "mix-matrix", matrix);
        gst_object_unref(access_units);
        gst_object_unref(channel_order);
    }

    if (object_pcm) {
        int length = snprintf(object_pcm_temp, sizeof object_pcm_temp, "%s.partial.XXXXXX", object_pcm);
        if (length < 0 || (size_t)length >= sizeof object_pcm_temp) {
            fprintf(stderr, "ERROR object PCM path is too long\n");
            stop_demux(8);
        }
        signal(SIGTERM, stop_demux);
        signal(SIGINT, stop_demux);
        int fd = mkstemp(object_pcm_temp);
        if (fd < 0) { perror(object_pcm); stop_demux(8); }
        object_pcm_pending = 1;
        close(fd);
    }
    if (truehd && !stream_pcm && !objects_only)
        gst_child_proxy_set(pipe, "truehd_output::location", output, NULL);
    if (object_pcm)
        gst_child_proxy_set(pipe, "object_pcm::location", object_pcm_temp, NULL);

    if (object_metadata) {
        void *probe = gst_bin_get_by_name(pipe, "metadata_probe");
        capture.iterate = dlsym(RTLD_DEFAULT, "dlb_audio_object_meta_iterate");
        unsigned long (*connect_signal)(void *, const char *, void (*)(void *, void *, void *),
                                        void *, void *, unsigned int) = dlsym(RTLD_DEFAULT, "g_signal_connect_data");
        if (!probe || !capture.iterate || !connect_signal) {
            fprintf(stderr, "ERROR Dolby object metadata interface is unavailable\n");
            stop_demux(8);
        }
        int length = snprintf(metadata_temp, sizeof metadata_temp, "%s.partial.XXXXXX", object_metadata);
        if (length < 0 || (size_t)length >= sizeof metadata_temp) stop_demux(8);
        int fd = mkstemp(metadata_temp);
        if (fd < 0) { perror(object_metadata); stop_demux(8); }
        metadata_pending = 1;
        capture.file = fdopen(fd, "w");
        if (!capture.file) { close(fd); stop_demux(8); }
        if (!connect_signal(probe, "handoff", capture_truehd_metadata, &capture, NULL, 0)) stop_demux(8);
        gst_object_unref(probe);
    }

    if (cbi_height_render && !stream_pcm) {
        int fd = open(output, O_WRONLY | O_CREAT | O_EXCL, 0666);
        if (fd < 0) { perror(output); stop_demux(8); }
        close(fd);
    }

    if (gst_element_set_state(pipe, GST_STATE_PLAYING) == GST_STATE_CHANGE_FAILURE) {
        fprintf(stderr, "ERROR could not start pipeline\n");
        if (cbi_height_render && !stream_pcm) unlink(output);
        gst_object_unref(pipe);
        stop_demux(4);
    }

    void *bus = gst_element_get_bus(pipe);
    int rc = 0;
    int last_pct = -1;
    int demux_reaped = 0;
    int demux_status = 0;

    for (;;) {
        if (atomic_load(&cbi_presentation_changed)) break;
        if (stream_pcm && !drain_pcm_pipe(pcm_pipe[0], &pcm_bytes, 0)) {
            fprintf(stderr, "[ERROR] Could not forward decoded PCM to playback\n");
            rc = 9;
            break;
        }
        if (demux_pid > 0 && !demux_reaped) {
            pid_t finished = waitpid((pid_t)demux_pid, &demux_status, WNOHANG);
            if (finished > 0) {
                demux_reaped = 1;
                demux_pid = -1;
                if (!WIFEXITED(demux_status) || WEXITSTATUS(demux_status) != 0) {
                    fprintf(stderr, "[ERROR] FFmpeg demux failed before audio completed\n");
                    rc = 8;
                    break;
                }
            }
        }
        /* One wait for both terminal events: filtered pops discard messages
         * outside their mask. Separate ERROR/EOS waits silently lose errors. */
        /* PCM and bus messages arrive independently. Never wait on the bus
         * while fdsink can fill its pipe and stall the decoder. */
        void *msg = gst_bus_timed_pop_filtered(bus, stream_pcm ? 0 : 100 * 1000000ULL,
                                               GST_MESSAGE_ERROR | GST_MESSAGE_EOS);
        if (msg) {
            const void *structure = gst_message_get_structure(msg);
            if (structure && gst_structure_has_name(structure, "GstMessageError")) {
                GError *merr = NULL;
                gchar *debug = NULL;
                gst_message_parse_error(msg, &merr, &debug);
                fprintf(stderr, "[ERROR] %s\n%s\n",
                        merr && merr->message ? merr->message : "unknown", debug ? debug : "");
                rc = 5;
            }
            gst_mini_object_unref(msg);
            break;
        }
        if (!stream_pcm && progress_total > 0) {
            unsigned long long size = file_size(output);
            /* WAV 头约 44-80 字节，扣除后按音频体量估算 */
            unsigned long long body = size > 128 ? size - 128 : 0;
            int pct = (int)((body * 100ULL) / progress_total);
            if (pct > 100) pct = 100;
            if (pct != last_pct) {
                last_pct = pct;
                printf("progress=%d\n", pct);
                fflush(stdout);
            }
        }
        if (stream_pcm) {
            /* Wake as soon as PCM is readable; only idle streams wait up to
             * 5 ms before checking terminal bus events again. */
            struct pollfd pcm_ready = {pcm_pipe[0], POLLIN, 0};
            if (poll(&pcm_ready, 1, 5) < 0 && errno != EINTR) {
                perror("PCM pipe poll");
                rc = 9;
                break;
            }
        }
    }
    if (stream_pcm || cbi_height_render) gst_element_set_state(pipe, GST_STATE_NULL);
    if (atomic_load(&cbi_presentation_changed)) {
        fprintf(stderr, "ERROR TrueHD presentation changed from CBI during 7.1.4 rendering\n");
        rc = 7;
    }
    if (stream_pcm) {
        close(pcm_pipe[1]);
        pcm_pipe[1] = -1;
        if (rc == 0 && !drain_pcm_pipe(pcm_pipe[0], &pcm_bytes, 1)) {
            fprintf(stderr, "[ERROR] Could not finish forwarding decoded PCM\n");
            rc = 9;
        }
        close(pcm_pipe[0]);
        pcm_pipe[0] = -1;
        if (rc == 0 && pcm_bytes == 0) {
            fprintf(stderr, "ERROR %s decoder produced no PCM\n",
                    truehd ? "TrueHD" : ac4 ? "AC-4" : "E-AC-3");
            rc = 6;
        }
    }

    if (demux_pid > 0) {
        int child_status = 0;
        if (rc != 0) kill((pid_t)demux_pid, SIGTERM);
        pid_t waited;
        do { waited = waitpid((pid_t)demux_pid, &child_status, 0); } while (waited < 0 && errno == EINTR);
        demux_pid = -1;
        if (waited < 0 || !WIFEXITED(child_status) || WEXITSTATUS(child_status) != 0) {
            fprintf(stderr, "[ERROR] FFmpeg demux did not complete successfully\n");
            rc = 8;
        }
    }
    if (input_fd >= 0) close(input_fd);
    if (!stream_pcm && !objects_only && rc == 0) {
        unsigned long long output_size = file_size(output);
        if (output_size == 0 || ((ac4 || truehd) && output_size <= 128)) {
            if (ac4) {
                fprintf(stderr,
                        "ERROR AC-4 decoder produced no PCM. The selected presentation "
                        "or AC-4 profile is unsupported by the bundled Dolby decoder.\n");
            } else {
                fprintf(stderr,
                        "ERROR no audio decoded. The selected track may not be "
                        "%s, or the stream is unsupported.\n", truehd ? "TrueHD" : "E-AC-3");
            }
            rc = 6;
        }
    }
    if (object_pcm) {
        gst_element_set_state(pipe, GST_STATE_NULL);
        if (object_metadata) {
            int close_error = fclose(capture.file);
            if (rc == 0 && (capture.failed || close_error || !capture.records ||
                            file_size(object_pcm_temp) != capture.frame * (16 * 4))) {
                fprintf(stderr, "ERROR incomplete TrueHD object metadata\n");
                rc = 6;
            }
        }
        if (rc == 0) {
            unsigned long long size = file_size(object_pcm_temp);
            if (size == 0 || size % (16 * 4) != 0) {
                fprintf(stderr, "ERROR incomplete TrueHD object PCM\n");
                rc = 6;
            } else if (link(object_pcm_temp, object_pcm) != 0) {
                perror(object_pcm);
                rc = 8;
            } else if (object_metadata && link(metadata_temp, object_metadata) != 0) {
                perror(object_metadata);
                unlink(object_pcm);
                rc = 8;
            }
        }
        if (metadata_pending) unlink(metadata_temp);
        metadata_pending = 0;
        unlink(object_pcm_temp);
        object_pcm_pending = 0;
    }
    if (cbi_height_render && !stream_pcm && rc != 0) unlink(output);
    if (!stream_pcm) {
        puts(rc == 0 ? "DONE" : "ERROR");
        fflush(stdout);
    }

    /* 硬退出：大管线的 GStreamer 析构可能阻塞，短命进程交由系统回收。 */
    _exit(rc);
}
