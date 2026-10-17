// macOS bridge for the decoder used by nilaoda/av3a_decoder's reference workflow.
// stdout is an 8-byte (rate, channels) header followed by interleaved float PCM.
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <math.h>
#include <signal.h>
#include "vivid_wav.h"
#include "avs3_rom_com.h"
#include "avs3_prot_com.h"
#include "avs3_prot_dec.h"

typedef struct {
    FILE *file;
    int packetSize, prefix, pid, continuity;
    uint8_t packet[204];
    size_t offset, end;
    long pesRemaining;
} Input;
typedef struct { int rate, config, channels, nn, bitrate, payload; } Header;
typedef struct { const char *name; double azimuth, elevation; } Speaker;
static const Speaker speakers[] = {
    {"L",-30,0},{"R",30,0},{"C",0,0},{"LFE",0,0},
    {"Ls",-110,0},{"Rs",110,0},{"Lrs",-150,0},{"Rrs",150,0},
    {"Lw",-60,0},{"Rw",60,0},{"Ltf",-30,35},{"Rtf",30,35},
    {"Ltm",-90,45},{"Rtm",90,45},{"Ltr",-135,35},{"Rtr",135,35},
    {"Cs",180,0},{"Ts",0,90}
};
static char errorMessage[256];
static int fail(const char *text) { snprintf(errorMessage,sizeof(errorMessage),"%s",text); return -1; }
static unsigned bits(const uint8_t *p,int start,int count) {
    unsigned value=0; for(int i=0;i<count;i++) value=(value<<1)|((p[(start+i)/8]>>(7-(start+i)%8))&1); return value;
}
static int header(const uint8_t *p,Header *h) {
    if(bits(p,0,16)!=0xfff2 || bits(p,16,1)!=0) return fail("Invalid AVS3 audio sync/header.");
    if(bits(p,20,3)!=0) return fail("This decoder bridge currently supports channel-based Audio Vivid; object/HOA profiles require a renderer.");
    int nn=bits(p,17,3), fs=bits(p,23,4), config=bits(p,35,7), resolution=bits(p,42,2), br=bits(p,44,4);
    if(nn>1 || fs!=2 || resolution>2 || config>10 || config==4 || config==5)
        return fail("Unsupported Audio Vivid header configuration (48 kHz channel audio is supported).");
    const long *table=codecBitrateConfigTable[config].bitrateTable;
    if(!table || table[br]<=0) return fail("Unsupported Audio Vivid bitrate.");
    int channels=config==0?1:(config==1?2:0);
    for(int i=0;i<AVS3_SIZE_MC_CONFIG_TABLE;i++) if(mcChannelConfigTable[i].channelNumConfig==config) channels=mcChannelConfigTable[i].numChannels;
    if(channels<1 || channels>MAX_CHANNELS) return fail("Invalid Audio Vivid channel count.");
    *h=(Header){48000,config,channels,nn,(int)table[br],(int)ceilf(((int)((float)table[br]/48000*1024)-56)/8.0f)};
    if(h->payload<1 || h->payload>MAX_BS_BYTES) return fail("Invalid Audio Vivid frame length.");
    return 0;
}
static int open_input(Input *in,const char *path) {
    memset(in,0,sizeof(*in)); in->pid=-1; in->continuity=-1; in->pesRemaining=-1;
    in->file=fopen(path,"rb"); if(!in->file) return fail("Cannot open input audio.");
    uint8_t p[612]; size_t n=fread(p,1,sizeof(p),in->file); rewind(in->file);
    if(n>=7 && p[0]==0xff && p[1]==0xf2) return 0;
    int sizes[]={188,192,204};
    for(int i=0;i<3;i++) {
        int prefix=sizes[i]==192?4:0;
        if(n>(size_t)(prefix+sizes[i]*2) && p[prefix]==0x47 && p[prefix+sizes[i]]==0x47 && p[prefix+sizes[i]*2]==0x47) {
            in->packetSize=sizes[i]; in->prefix=prefix; return 0;
        }
    }
    return fail("No AVS3 audio elementary stream or MPEG-TS stream found.");
}
static int packet_payload(Input *in) {
    for(;;) {
        size_t n=fread(in->packet,1,in->packetSize,in->file);
        if(n==0) return ferror(in->file)?fail("Input read failed."):0;
        if(n!=(size_t)in->packetSize) return fail("Truncated MPEG-TS packet.");
        uint8_t *p=in->packet+in->prefix;
        if(p[0]!=0x47) return fail("Lost MPEG-TS packet sync.");
        int pid=((p[1]&31)<<8)|p[2], control=(p[3]>>4)&3;
        if(in->pid>=0 && pid!=in->pid) continue;
        if(!(control&1)) continue;
        if((p[1]&0x80) || (p[3]&0xc0)) { if(pid==in->pid) return fail("Damaged or encrypted Audio Vivid TS packet."); else continue; }
        size_t start=4, end=188;
        if(control&2) start+=1+p[4];
        if(start>=end) continue;
        int cc=p[3]&15;
        if(pid==in->pid && in->continuity>=0) {
            if(cc==in->continuity) continue;
            if(cc!=((in->continuity+1)&15) && !(control&2 && p[4]>0 && (p[5]&0x80))) return fail("Missing Audio Vivid TS packets.");
        }
        if(p[1]&0x40) {
            if(end-start<9 || p[start]!=0 || p[start+1]!=0 || p[start+2]!=1) continue;
            int length=(p[start+4]<<8)|p[start+5];
            int extra=p[start+8];
            size_t payload=start+9+extra;
            if(payload>end) return fail("Unsupported fragmented PES header.");
            if(in->pid<0) {
                if(end-payload<7 || p[payload]!=0xff || p[payload+1]!=0xf2) continue;
                // Select by sync even for unsupported profiles, so the caller
                // reports the real configuration error rather than an empty TS.
                in->pid=pid;
            }
            if(length && length<3+extra) return fail("Invalid MPEG-TS PES length.");
            in->pesRemaining=length?length-3-extra:-1;
            start=payload;
        } else if(in->pid<0) continue;
        in->continuity=cc;
        if(in->pesRemaining==0) continue;
        if(in->pesRemaining>0 && end-start>(size_t)in->pesRemaining) end=start+in->pesRemaining;
        if(in->pesRemaining>0) in->pesRemaining-=end-start;
        in->offset=in->prefix+start; in->end=in->prefix+end;
        if(start<end) return 1;
    }
}
static int read_bytes(Input *in,uint8_t *p,size_t count) {
    if(!in->packetSize) {
        size_t n=fread(p,1,count,in->file);
        return n==count?1:(n==0 && !ferror(in->file)?0:fail("Truncated Audio Vivid frame."));
    }
    size_t copied=0;
    while(copied<count) {
        if(in->offset==in->end) {
            int status=packet_payload(in);
            if(status<=0) return status==0 && copied>0?fail("Truncated Audio Vivid PES/frame."):status;
        }
        size_t n=in->end-in->offset; if(n>count-copied) n=count-copied;
        memcpy(p+copied,in->packet+in->offset,n); in->offset+=n; copied+=n;
    }
    return 1;
}
static int read_frame(Input *in,uint8_t *head,uint8_t *payload,Header *h) {
    int n=read_bytes(in,head,7); if(n<=0) return n;
    if(header(head,h)<0) return -1;
    n=read_bytes(in,payload,h->payload); if(n<=0) return fail("Incomplete Audio Vivid frame payload.");
    unsigned crc=(bits(head,27,8)<<8)|bits(head,48,8);
    if(Crc16(payload,h->payload)!=crc) return fail("Audio Vivid frame CRC mismatch.");
    return 1;
}
static const char *source_names(int config) {
    switch(config) {
        case 0:return "C"; case 1:return "L,R"; case 2:return "L,R,C,LFE,Ls,Rs";
        case 3:return "L,R,C,LFE,Ls,Rs,Lrs,Rrs"; case 6:return "L,R,Ls,Rs";
        case 7:return "L,R,C,LFE,Ls,Rs,Ltf,Rtf";
        case 8:return "L,R,C,LFE,Ls,Rs,Ltf,Rtf,Ltr,Rtr";
        case 9:return "L,R,C,LFE,Ls,Rs,Lrs,Rrs,Ltf,Rtf";
        case 10:return "L,R,C,LFE,Ls,Rs,Lrs,Rrs,Ltf,Rtf,Ltr,Rtr";
    }
    return "";
}
static int names(const char *text,int *indices) {
    char buffer[256]; if(strlen(text)>=sizeof(buffer)) return fail("Invalid target layout.");
    strcpy(buffer,text); int count=0; char *save=NULL;
    for(char *p=strtok_r(buffer,", ",&save);p;p=strtok_r(NULL,", ",&save)) {
        int index=-1;
        for(int i=0;i<(int)(sizeof(speakers)/sizeof(*speakers));i++) if(strcmp(p,speakers[i].name)==0) index=i;
        if(index<0 || count>=24) return fail("Unsupported target speaker name.");
        for(int i=0;i<count;i++) if(indices[i]==index) return fail("Duplicate target speaker.");
        indices[count++]=index;
    }
    return count>0?count:fail("Empty target layout.");
}
static void direction(int index,double v[3]) {
    double az=speakers[index].azimuth*M_PI/180,el=speakers[index].elevation*M_PI/180;
    v[0]=sin(az)*cos(el);v[1]=cos(az)*cos(el);v[2]=sin(el);
}
static void matrix(float mix[24][16],int *src,int ns,int *dst,int nd) {
    memset(mix,0,24*16*sizeof(float));
    for(int s=0;s<ns;s++) {
        int exact=-1; for(int d=0;d<nd;d++) if(src[s]==dst[d]) exact=d;
        if(exact>=0) {mix[exact][s]=1;continue;}
        if(nd==2 && dst[0]==0 && dst[1]==1) {
            double az=speakers[src[s]].azimuth;
            if(src[s]==3) {mix[0][s]=mix[1][s]=0.5f;}
            else if(az<0) mix[0][s]=0.70710678f;
            else if(az>0 && az<180) mix[1][s]=0.70710678f;
            else mix[0][s]=mix[1][s]=0.70710678f;
            continue;
        }
        if(src[s]==3) continue;
        double from[3],best=-2; direction(src[s],from); int nearest=-1;
        for(int d=0;d<nd;d++) {
            if(dst[d]==3) continue;
            double to[3];direction(dst[d],to); double dot=from[0]*to[0]+from[1]*to[1]+from[2]*to[2];
            if(dot>best) {best=dot;nearest=d;}
        }
        if(nearest>=0) mix[nearest][s]=0.70710678f;
    }
}
static void word32(FILE *f,uint32_t n) {uint8_t p[]={n,n>>8,n>>16,n>>24};fwrite(p,1,4,f);}
int main(int argc,char **argv) {
    setvbuf(stderr,NULL,_IOLBF,0);
    if(argc<3 || (strcmp(argv[1],"probe") && strcmp(argv[1],"inspect") && strcmp(argv[1],"stream") && strcmp(argv[1],"decode") && strcmp(argv[1],"extract"))) {
        fprintf(stderr,"usage: vivid probe input | inspect input | stream input channels | decode input channels output.wav | extract input output.av3a\n");return 2;
    }
    int inspect=!strcmp(argv[1],"inspect"), probe=!strcmp(argv[1],"probe") || inspect, extract=!strcmp(argv[1],"extract");
    if((!probe && argc<4) || (!strcmp(argv[1],"decode") && argc<5)) return 2;
    Input in;int result=1;FILE *out=NULL;AVS3DecoderHandle decoder=NULL;
    if(open_input(&in,argv[2])<0) goto done;
    uint8_t head[7],payload[MAX_BS_BYTES];Header first={0},current;
    int src[16],dst[24],nd=0;float mix[24][16];int64_t frames=0;uint64_t written=0;
    if(extract) {out=fopen(argv[3],"wb");if(!out){fail("Cannot create elementary stream.");goto done;}}
    int status;
    while((status=read_frame(&in,head,payload,&current))>0) {
        if(!frames) {
            first=current;
            if(!probe && !extract) {
                int ns=names(source_names(first.config),src);nd=names(argv[3],dst);
                if(ns!=first.channels || nd<1) goto done;
                // Downmix only. Never create output speakers by padding with silence.
                for(int d=0;d<nd;d++) {
                    int present=nd==1 && dst[d]==2; // Mono fold-down.
                    for(int s=0;s<ns;s++) if(dst[d]==src[s]) present=1;
                    if(!present) {fail("Target layout adds speakers absent from the Audio Vivid source; silent channel padding is unsupported.");goto done;}
                }
                matrix(mix,src,ns,dst,nd);
                decoder=calloc(1,sizeof(*decoder));if(!decoder){fail("Cannot allocate decoder.");goto done;}
                if(!Avs3ParseBsFrameHeader(decoder,head,1,NULL)) {fail("Decoder rejected header.");free(decoder);decoder=NULL;goto done;}
                FILE *model=NULL;if(Avs3InitDecoder(decoder,&model,"")<0) {fail("Decoder initialization failed.");goto done;}
                fprintf(stderr,"[INFO] source rate=%d channels=%d configuration=%d model=%s bitrate=%d order=%s\n",first.rate,first.channels,first.config,first.nn==0?"MAIN":"LC",first.bitrate,source_names(first.config));
                fprintf(stderr,"[INFO] target channels=%d order=%s format=F32LE mode=%s\n",nd,argv[3],argv[1]);
                if(!strcmp(argv[1],"decode")) {
                    out=fopen(argv[4],"wb+");if(!out){fail("Cannot create WAV output.");goto done;}
                    if(vivid_wav_header(out,first.rate,nd,0)<0) {fail("Cannot write WAV header.");goto done;}
                    fprintf(stderr,"[INFO] WAV container=RIFF; automatic RF64 for large files\n");
                } else {out=stdout;word32(out,first.rate);word32(out,nd);fflush(out);}
            }
        } else if(current.config!=first.config || current.rate!=first.rate || current.nn!=first.nn) {fail("Audio Vivid configuration changes within the stream are unsupported.");goto done;}
        if(extract) {if(fwrite(head,1,7,out)!=7 || fwrite(payload,1,current.payload,out)!=(size_t)current.payload){fail("Elementary stream write failed.");goto done;}}
        if(decoder) {
            uint16_t crc;if(!Avs3ParseBsFrameHeader(decoder,head,0,&crc)){fail("Invalid frame header.");goto done;}
            memcpy(decoder->hBitstream->bitstream,payload,current.payload);
            int16_t pcm[MAX_CHANNELS*FRAME_LEN];float rendered[24*FRAME_LEN];
            Avs3Decode(decoder,pcm);ResetBitstream(decoder->hBitstream);
            for(int f=0;f<FRAME_LEN;f++) for(int d=0;d<nd;d++) {
                float value=0;for(int s=0;s<first.channels;s++)value+=(float)pcm[f*first.channels+s]/32768*mix[d][s];
                rendered[f*nd+d]=value;
            }
            if(written>(uint64_t)INT64_MAX-VIVID_WAV_HEADER_SIZE-(uint64_t)FRAME_LEN*nd*4){fail("PCM output exceeds the supported 64-bit file size.");goto done;}
            if(fwrite(rendered,sizeof(float),FRAME_LEN*nd,out)!=(size_t)FRAME_LEN*nd){fail("PCM write failed.");goto done;}
            written+=(uint64_t)FRAME_LEN*nd*4;
        }
        frames++;
        if(inspect) break;
        if(decoder && frames%24==0) fprintf(stderr,"frames=%lld\n",(long long)frames);
    }
    if(status<0 || !frames) {if(!errorMessage[0])fail("No complete Audio Vivid frames found.");goto done;}
    if(probe) fprintf(stdout,"{\"sampleRate\":%d,\"channels\":%d,\"configuration\":%d,\"bitrate\":%d,\"frames\":%lld,\"duration\":%.9f,\"channelOrder\":\"%s\"}\n",first.rate,first.channels,first.config,first.bitrate,(long long)frames,(double)frames*FRAME_LEN/first.rate,source_names(first.config));
    if(decoder && out!=stdout) {
        if(vivid_wav_header(out,first.rate,nd,written)<0) {fail("Cannot finalize WAV/RF64 header.");goto done;}
        fprintf(stderr,"[INFO] WAV finalized container=%s file_bytes=%llu data_bytes=%llu sample_frames=%llu\n",vivid_wav_is_rf64(written)?"RF64":"RIFF",(unsigned long long)(written+VIVID_WAV_HEADER_SIZE),(unsigned long long)written,(unsigned long long)(written/(nd*4)));
    }
    if(out && (fflush(out)!=0 || ferror(out))) {fail("Output write failed.");goto done;}
    if(decoder) fprintf(stderr,"frames=%lld\n",(long long)frames);
    if(decoder) fprintf(stderr,"[INFO] decoded frames=%lld pcm_frames=%lld pcm_bytes=%llu duration=%.6f\n",(long long)frames,(long long)frames*FRAME_LEN,(unsigned long long)written,(double)frames*FRAME_LEN/first.rate);
    result=0;
done:
    if(decoder) Avs3DecoderDestroy(decoder);
    if(in.file)fclose(in.file);
    if(out && out!=stdout && fclose(out)!=0 && !result) {fail("Output close failed.");result=1;}
    if(result)fprintf(stderr,"[ERROR] Audio Vivid: %s\n",errorMessage[0]?errorMessage:"Decode failed.");
    return result;
}
