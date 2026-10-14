/*
 * eac3dec_helper — Dolby Reference Player 解码内核的调用外壳
 *
 * 架构 x86_64（Apple Silicon 上经 Rosetta 2 运行），因为 Dolby 私有
 * 解码库只提供 x86_64 切片。
 *
 * 管线：
 *   容器输入 (.m4a/.mp4/.mov)
 *     bundled ffmpeg -map 0:a:N -c:a copy -f eac3 pipe:1
 *       → fdsrc ! dlbac3parse enable-metadata=true   ← 开启对象音频（Atmos）元数据
 *       ! dlbaudiodecbin out-ch-config=<N>
 *       ! audioconvert ! audio/x-raw,format=<FMT>,channels=<C>,rate=48000
 *       ! wavenc ! filesink
 *   裸码流输入 (.ec3/.eac3/.ac3/.eb3/.mlp/.thd)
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
#include <unistd.h>
#include <mach-o/dyld.h>
#include <libgen.h>
#include <time.h>
#include <signal.h>
#include <sys/wait.h>
#include <errno.h>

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
extern void *gst_parse_launch(const char *pipeline, GError **err);
extern int   gst_element_set_state(void *elem, int state);
extern void *gst_element_get_bus(void *elem);
extern void *gst_bus_timed_pop_filtered(void *bus, unsigned long long timeout_ns, guint types);
extern const void *gst_message_get_structure(void *msg);
extern int gst_structure_has_name(const void *structure, const char *name);
extern void  gst_message_parse_error(void *msg, GError **err, gchar **debug);
extern void  gst_mini_object_unref(void *obj);
extern void  gst_object_unref(void *obj);

/* ---- 布局表 ---- */
typedef struct { const char *name; int eval; int ch; } Layout;
static const Layout LAYOUTS[] = {
    {"2.0",   0,  2}, {"3.1",   3,  4}, {"5.1",   7,  6}, {"7.1",  11,  8},
    {"9.1",  12, 10}, {"5.1.2", 13, 8}, {"5.1.4", 14, 10}, {"7.1.2", 15, 10},
    {"7.1.4", 16, 12}, {"7.1.6", 17, 14}, {"9.1.2", 18, 12}, {"9.1.4", 19, 14},
    {"9.1.6", 20, 16},
};
#define NLAYOUTS (int)(sizeof(LAYOUTS) / sizeof(LAYOUTS[0]))

static const char *SYSTEM_DRP_ROOT =
    "/Applications/Dolby/Dolby Reference Player.app";

static void usage(const char *prog) {
    fprintf(stderr,
        "usage: %s [options] <input> <output> <layout>\n"
        "  --dolby-root PATH     手动指定解码内核位置\n"
        "  --track N            选择音轨（容器输入，默认 0）\n"
        "  --format FMT         样本格式：S16LE / S24LE / S32LE（默认 S32LE）\n"
        "  --progress-total N   预期输出音频字节数，用于进度上报\n"
        "layouts: 2.0 3.1 5.1 7.1 9.1 5.1.2 5.1.4 7.1.2 7.1.4 7.1.6 9.1.2 9.1.4 9.1.6\n",
        prog);
}

static int has_suffix(const char *s, const char *suf) {
    size_t ls = strlen(s), lf = strlen(suf);
    if (ls < lf) return 0;
    return strcasecmp(s + ls - lf, suf) == 0;
}

static int is_raw_stream(const char *path) {
    return has_suffix(path, ".ec3") || has_suffix(path, ".eac3") ||
           has_suffix(path, ".ac3") || has_suffix(path, ".eb3") ||
           has_suffix(path, ".mlp") || has_suffix(path, ".thd");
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

/* Containers are demuxed by the bundled FFmpeg. The legacy qtdemux can
 * generate corrupt PTS after 14.848s in valid M4A files (see docs). */
static volatile sig_atomic_t demux_pid = -1;
static void stop_demux(int sig) {
    if (demux_pid > 0) kill((pid_t)demux_pid, SIGTERM);
    _exit(128 + sig);
}

int main(int argc, char **argv) {
    const char *explicit_root = NULL;
    const char *input = NULL, *output = NULL, *layout_name = NULL;
    const char *format = "S32LE";
    int track = 0;
    int stream_pcm = 0;
    int stdin_eac3 = 0;
    unsigned long long progress_total = 0;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--stdin-eac3") == 0) {
            stdin_eac3 = 1;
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

    /* 格式白名单：只接受内核实际支持的三种 */
    if (strcmp(format, "S16LE") != 0 && strcmp(format, "S24LE") != 0 &&
        strcmp(format, "S32LE") != 0) {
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

    int eval = -1, channels = -1;
    for (int i = 0; i < NLAYOUTS; i++)
        if (strcmp(LAYOUTS[i].name, layout_name) == 0) {
            eval = LAYOUTS[i].eval; channels = LAYOUTS[i].ch; break;
        }
    if (eval < 0) {
        fprintf(stderr, "ERROR unknown layout: %s\n", layout_name);
        return 2;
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
    snprintf(registry, sizeof registry, "%s/eac3dec-registry.bin", tmp);

    setenv("GST_PLUGIN_PATH_1_0", plugins, 1);
    setenv("GST_PLUGIN_SYSTEM_PATH_1_0", "", 1);
    setenv("GST_PLUGIN_SCANNER_1_0", scanner, 1);
    setenv("GST_REGISTRY_1_0", registry, 1);
    setenv("GST_REGISTRY_UPDATE", "yes", 1);
    setenv("ORC_CODE", "backup", 1);   /* 规避 noexec 挂载下的 ORC JIT 限制 */
    setenv("TMPDIR", tmp, 1);

    gst_init(&argc, &argv);

    char pipeline[16384];
    const char *decoder =
        "dlbac3parse enable-metadata=true ! dlbaudiodecbin out-ch-config=%d ! "
        "audioconvert ! audio/x-raw,format=%s,channels=%d,rate=48000 ! "
        "wavenc ! filesink location=\"%s\"";

    if (stream_pcm) {
        decoder = "dlbac3parse enable-metadata=true ! dlbaudiodecbin out-ch-config=%d ! "
                  "audioconvert ! audio/x-raw,format=%s,channels=%d,rate=48000,layout=interleaved ! fdsink fd=1 sync=false";
        int header[2] = {48000, channels};
        fwrite(header, sizeof(header), 1, stdout);
        fflush(stdout);
    }
    int demux_fd = -1;
    if (stdin_eac3) {
        char tail[8192];
        snprintf(tail, sizeof tail, decoder, eval, format, channels, output);
        snprintf(pipeline, sizeof pipeline, "fdsrc fd=0 ! %s", tail);
    } else if (is_raw_stream(input)) {
        char tail[8192];
        snprintf(tail, sizeof tail, decoder, eval, format, channels, output);
        snprintf(pipeline, sizeof pipeline,
                 "filesrc location=\"%s\" ! %s", input, tail);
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
        if (pipe(descriptors) != 0) { perror("demux pipe"); return 8; }
        snprintf(track_map, sizeof track_map, "0:a:%d", track);
        signal(SIGTERM, stop_demux);
        signal(SIGINT, stop_demux);
        pid_t child = fork();
        if (child == 0) {
            dup2(descriptors[1], STDOUT_FILENO);
            close(descriptors[0]); close(descriptors[1]);
            execl(ffmpeg, ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error",
                  "-i", input, "-map", track_map, "-c:a", "copy",
                  "-f", "eac3", "pipe:1", (char *)NULL);
            _exit(127);
        }
        close(descriptors[1]);
        if (child < 0) { close(descriptors[0]); perror("demux fork"); return 8; }
        demux_pid = child;
        demux_fd = descriptors[0];
        fprintf(stderr, "[INFO] FFmpeg extracting E-AC-3 without re-encoding; Dolby decoding PCM\n");
        char tail[8192];
        snprintf(tail, sizeof tail, decoder, eval, format, channels, output);
        snprintf(pipeline, sizeof pipeline, "fdsrc fd=%d ! %s", demux_fd, tail);
    }

    GError *err = NULL;
    void *pipe = gst_parse_launch(pipeline, &err);
    if (!pipe) {
        fprintf(stderr, "ERROR pipeline construction failed: %s\n",
                err && err->message ? err->message : "unknown");
        stop_demux(3);
    }

    if (gst_element_set_state(pipe, GST_STATE_PLAYING) == GST_STATE_CHANGE_FAILURE) {
        fprintf(stderr, "ERROR could not start pipeline\n");
        gst_object_unref(pipe);
        stop_demux(4);
    }

    void *bus = gst_element_get_bus(pipe);
    int rc = 0;
    int last_pct = -1;
    int demux_reaped = 0;
    int demux_status = 0;

    for (;;) {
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
        void *msg = gst_bus_timed_pop_filtered(bus, 100 * 1000000ULL,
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
    if (demux_fd >= 0) close(demux_fd);
    if (stream_pcm) _exit(rc);
    if (rc == 0) {
        if (file_size(output) == 0) {
            fprintf(stderr,
                    "ERROR no audio decoded. The selected track may not be "
                    "E-AC-3, or the stream is unsupported.\n");
            rc = 6;
        } else {
            printf("DONE\n");
            fflush(stdout);
        }
    } else {
        printf("ERROR\n");
        fflush(stdout);
    }

    /* 硬退出：大管线的 GStreamer 析构可能阻塞，短命进程交由系统回收。 */
    _exit(rc);
}
