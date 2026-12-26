#include <stdio.h>
#include <stddef.h>
#include <stdlib.h>
#include <stdint.h>
#include <unistd.h>
/* The bundled x86_64 GStreamer runtime does not ship development headers. */
extern void gst_init(int *, char ***);
extern void gst_child_proxy_set(void *, const char *, ...);
extern const void *gst_message_get_structure(void *);
extern int gst_structure_has_name(const void *, const char *);
extern void *dlb_audio_object_meta_add(void *, const void *, size_t, size_t, size_t);
extern void *gst_parse_launch(const char *,void **);
extern void *gst_bin_get_by_name(void *,const char *);
extern void *gst_buffer_new_allocate(void *,size_t,void *);
extern size_t gst_buffer_fill(void *,size_t,const void *,size_t);
extern int gst_element_set_state(void *,int);
extern uint64_t gst_app_src_get_current_level_bytes(void *);
extern int gst_app_src_push_buffer(void *,void *);
extern int gst_app_src_end_of_stream(void *);
extern void *gst_element_get_bus(void *);
extern void *gst_bus_timed_pop_filtered(void *,unsigned long long,unsigned);
extern void gst_message_parse_error(void *,void **,char **);
typedef struct { unsigned domain; int code; char *message; } Error;
int main(int argc,char **argv) {
    if (argc != 9) return 2;
    unsigned channels = (unsigned)strtoul(argv[4], NULL, 10);
    uint64_t offset = strtoull(argv[5], NULL, 10);
    uint32_t frames = (uint32_t)strtoul(argv[6], NULL, 10);
    int config = atoi(argv[7]);
    uint32_t source_frames = (uint32_t)strtoul(argv[8], NULL, 10);
    if (channels < 1 || channels > 32 || !frames || frames % 32 || source_frames > frames || frames - source_frames > 31 || config < 0 || config > 20)
        return 2;
    FILE *file = fopen(argv[1],"rb");
    if(!file) return 2;
    unsigned char metadata[4096];
    FILE *pcm_file = fopen(argv[2],"rb");
    if(!pcm_file) return 2;
    uint32_t packet[2];
    int pending = fread(packet,sizeof packet,1,file) == 1;
    if(!pending || packet[0] != 0) return 2;
    if (fseeko(pcm_file, (off_t)offset, SEEK_SET)) return 2;
    gst_init(NULL,NULL);
    char desc[4096];
    snprintf(desc, sizeof desc,
             "appsrc name=input max-bytes=0 caps=\"audio/x-raw(meta:DlbObjectAudioMeta),"
             "format=F32LE,rate=48000,channels=%u,channel-mask=(bitmask)0,layout=interleaved,"
             "processing-block-size=32\" ! dlboar out-ch-config=%d ! filesink name=output sync=false",
             channels, config);
    void *error=NULL;
    void *pipeline=gst_parse_launch(desc,&error);
    if(error || !pipeline) {fprintf(stderr,"%s\n",error?((Error*)error)->message:"pipeline unavailable");return 1;}
    gst_child_proxy_set(pipeline, "output::location", argv[3], NULL);
    void *src=gst_bin_get_by_name(pipeline,"input");
    if(!gst_element_set_state(pipeline,4)) return 1;
    unsigned char pcm[2048*32*3];
    float samples[2048*32];
    void *bus = gst_element_get_bus(pipeline);
    void *message = NULL;
    uint32_t position = 0;
    while(position < frames) {
        message = gst_bus_timed_pop_filtered(bus, 0, 2);
        while (!message && gst_app_src_get_current_level_bytes(src) > 4 * 1024 * 1024) {
            usleep(1000);
            message = gst_bus_timed_pop_filtered(bus, 0, 2);
        }
        if (message) break;
        size_t bytes = 0;
        if(pending && packet[0] == position) {
            bytes=packet[1];
            if(!bytes || bytes>sizeof metadata || fread(metadata,1,bytes,file)!=bytes) return 2;
            pending=fread(packet,sizeof packet,1,file)==1;
        }
        uint32_t end = pending ? packet[0] : frames;
        if(end > frames) end=frames;
        if(end<=position) return 2;
        uint32_t n=end-position;
        if(n>2048) n=2048;
        uint32_t available = position < source_frames ? source_frames - position : 0;
        if (available > n) available = n;
        if (fread(pcm, channels * 3, available, pcm_file) != available) return 2;
        for (uint32_t i = available * channels * 3; i < n * channels * 3; ++i) pcm[i] = 0;
        for(uint32_t i=0;i<n*channels;++i) {
            int32_t signed_sample=(int32_t)((uint32_t)pcm[3*i]<<8 | (uint32_t)pcm[3*i+1]<<16 | (uint32_t)pcm[3*i+2]<<24);
            samples[i]=signed_sample/2147483648.0f;
        }
        size_t size=n*channels*sizeof(float);
        void *buffer=gst_buffer_new_allocate(NULL,size,NULL);
        gst_buffer_fill(buffer,0,samples,size);
        if((bytes && !dlb_audio_object_meta_add(buffer, metadata, bytes, 0, 0)) || gst_app_src_push_buffer(src,buffer)) return 1;
        position+=n;
    }
    if (!message) {
        gst_app_src_end_of_stream(src);
        message = gst_bus_timed_pop_filtered(bus, 60000000000ULL, 3);
    }
    if (!message) {
        fprintf(stderr, "ajoctest: renderer timed out\n");
        gst_element_set_state(pipeline, 1);
        return 1;
    }
    const void *structure = gst_message_get_structure(message);
    char *debug = NULL;
    if (structure && gst_structure_has_name(structure, "GstMessageError"))
        gst_message_parse_error(message, &error, &debug);
    gst_element_set_state(pipeline, 1);
    if (error) {
        fprintf(stderr, "%s\n%s\n", ((Error *)error)->message, debug ? debug : "");
        return 1;
    }
    return position == frames ? 0 : 1;
}
