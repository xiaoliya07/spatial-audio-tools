// Accelerated implementation of arithmetic.py's half-open interval decoder.
#include <stdint.h>
#include <stddef.h>

typedef struct {
    const uint8_t *data;
    int length, bit;
    unsigned low, high, code;
} Reader;

static unsigned take(Reader *r) {
    int i = r->bit++;
    return i < r->length ? (r->data[i >> 3] >> (7 - (i & 7))) & 1 : 0;
}

static unsigned decode(Reader *r, const uint32_t *cuts, unsigned count) {
    unsigned span = r->high - r->low;
    unsigned rank = ((r->high - 1 - r->code) << 14) / span;
    unsigned a = 0, b = count;
    while (b-a > 1) {
        unsigned mid = (a+b)/2;
        if (cuts[mid] > rank) b = mid;
        else a = mid;
    }
    r->low = r->high - ((span*cuts[b]+16383) >> 14);
    r->high -= (span*cuts[a]+16383) >> 14;
    for (;;) {
        unsigned base;
        if (r->high <= 32768) base = 0;
        else if (r->low >= 32768) base = 32768;
        else if (r->low >= 16384 && r->high <= 49152) base = 16384;
        else return a;
        r->low = (r->low-base)*2;
        r->high = (r->high-base)*2;
        r->code = (r->code-base)*2 + take(r);
    }
}

int mh_window(const uint8_t *data, int bytes, int bit, const uint32_t *tables,
              const uint8_t *old, uint8_t *history, int32_t *out, int active) {
    if (bytes < 0 || bytes > 16777216 || bit < 0 || bit > bytes*8 || active > 512) return -1;
    Reader r = {data, bytes*8, bit, 0, 65536, 0};
    const uint32_t *major = tables + 742*3;
    const uint32_t *minor = major + 64*18;
    for (int i=0; i<16; ++i) r.code = 2*r.code + take(&r);
    for (int i=0; i<active; ++i) {
        unsigned key = old[i+2]*4096 + old[i+1]*256 + old[i]*16 + (i ? history[i-1] : 0);
        if (i>=4 && history[i-1]+history[i-2]+history[i-3]<5) key |= 65536;
        unsigned depth = 0, token;
        for (;;) {
            unsigned context = key | ((depth<7 ? depth : 7)<<17);
            int lo = 0, hi = 742;
            while (lo < hi) {
                int m = (lo+hi)/2;
                if (tables[m] < context) lo = m+1;
                else hi = m;
            }
            if (lo == 742) return -1;
            unsigned model = tables[lo + (tables[lo]==context ? 1484 : 742)];
            token = decode(&r,major+18*model,17);
            if (token != 16) break;
            if (++depth >= 30) return -1;
        }
        if (depth && !token) break;
        unsigned x = token%4, y = token/4;
        while (depth) {
            unsigned pair = decode(&r,minor+5*(!x ? 1 : !y ? 0 : 2),4);
            x = x*2 + pair%2;
            y = y*2 + pair/2;
            --depth;
        }
        history[i] = x+y >= 14 ? 15 : 1+x+y;
        out[2*i] = x;
        out[2*i+1] = y;
    }
    r.bit -= 14;
    for (int i=0; i<2*active; ++i)
        if (out[i] && !take(&r)) out[i] = -out[i];
    return r.bit <= r.length ? r.bit : -1;
}
