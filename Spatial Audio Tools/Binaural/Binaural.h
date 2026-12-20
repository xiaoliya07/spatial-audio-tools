#ifndef BINAURAL_H
#define BINAURAL_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
void brScopeFeed(const float *, const float *, int);
uint64_t brScopeRead(float *); // 2048 interleaved stereo frames
typedef struct BRRing BRRing;
BRRing *brCreate(void);
void brFree(BRRing *);
int brCount(BRRing *);
void brPush(BRRing *, const float *, int);
void brCaptureBegin(void);
void brCaptureEnd(void);
int brCaptureRead(float *, float *, int, int *);
int brCaptureError(void);
void brMonitorPull(BRRing *, float *, float *, int, int);
void brPull(BRRing *, float *, float *, int);
typedef struct BRBank BRBank;
typedef struct {
  int rate, points, taps;
} BRInfo;
typedef struct {
  float x, y, z, width;
  int lfe;
} BRPoint;
typedef struct {
  float gain, wet, yaw, pitch;
  int low, distance, limit, equalize;
  float trimDB;
  int clarity;
  float room;
  float lfeDelayMS;
  float presenceDB;
  float area, listeningDistance, earlyMix, lateMix, rt60;
  int roomEnabled;
  float roomWidth, roomDepth, roomHeight, earHeight;
  int speakers;
  float localization;
} BRControls;
BRBank *brLoad(const char *, int, BRInfo *, int *);
BRBank *brSystemBank(const float *, int, int, BRInfo *, int *);
void brUnload(BRBank *);
typedef struct BRDSP BRDSP;
BRDSP *brStart(int, int);
void brEnd(BRDSP *);
typedef struct { float early, late; } BRRoomLevels;
BRRoomLevels brRoomLevels(const BRDSP *);
void brRender(BRDSP *, BRBank *, const float *, const BRPoint *, BRControls,
              float *);
#ifdef __cplusplus
}
#endif
#endif
