#include <AudioToolbox/AudioToolbox.h>
#include <stdatomic.h>
#include <os/log.h>

// Upper bits identify the playback request. Lower bytes store the room and result.
enum { RoomPending, RoomSpeakerOutput, RoomSystemDefault, RoomApplied, RoomFailed };
static _Atomic uint64_t roomState = 0;

void SATSetFilmRoom(int room) {
    uint64_t previous = atomic_load(&roomState);
    uint64_t request = ((previous >> 16) + 1) << 16;
    atomic_store(&roomState, request | ((uint64_t)(room + 2) << 8));
}

int SATFilmRoomResult(void) {
    return (int)(atomic_load(&roomState) & 255);
}

static void publishResult(uint64_t request, int result) {
    atomic_compare_exchange_strong(&roomState, &request, (request & ~(uint64_t)255) | (uint64_t)result);
}

static void logMixerState(AudioUnit unit, UInt32 output) {
    UInt32 room = 0, enabled = 0;
    UInt32 size = sizeof(room);
    OSStatus roomStatus = AudioUnitGetProperty(unit, kAudioUnitProperty_ReverbRoomType, kAudioUnitScope_Global, 0, &room, &size);
    size = sizeof(enabled);
    OSStatus reverbStatus = AudioUnitGetProperty(unit, kAudioUnitProperty_UsesInternalReverb, kAudioUnitScope_Global, 0, &enabled, &size);
    os_log_info(OS_LOG_DEFAULT, "Film mixer output=%{public}u room=%{public}u (%{public}d) reverb=%{public}u (%{public}d)", output, room, roomStatus, enabled, reverbStatus);
}

static OSStatus initializeMixer(AudioUnit unit) {
    uint64_t request = atomic_load(&roomState);
    OSStatus status = AudioUnitInitialize(unit);
    int room = (int)((request >> 8) & 255) - 2;
    if (status || room < -1) return status;

    AudioComponentDescription component;
    AudioComponent instanceComponent = AudioComponentInstanceGetComponent(unit);
    if (!instanceComponent || AudioComponentGetDescription(instanceComponent, &component) ||
        component.componentType != kAudioUnitType_Mixer ||
        component.componentSubType != kAudioUnitSubType_SpatialMixer ||
        component.componentManufacturer != kAudioUnitManufacturer_Apple) return status;

    UInt32 output = 0;
    UInt32 size = sizeof(output);
    if (AudioUnitGetProperty(unit, kAudioUnitProperty_SpatialMixerOutputType, kAudioUnitScope_Global, 0, &output, &size)) return status;

    logMixerState(unit, output);
    if (output != kSpatialMixerOutputType_Headphones && output != kSpatialMixerOutputType_BuiltInSpeakers) {
        publishResult(request, RoomSpeakerOutput);
        return status;
    }
    if (room < 0) {
        publishResult(request, RoomSystemDefault);
        return status;
    }
    if ((atomic_load(&roomState) >> 8) != (request >> 8)) return status;

    UInt32 preset = (UInt32)room;
    OSStatus roomStatus = AudioUnitSetProperty(unit, kAudioUnitProperty_ReverbRoomType, kAudioUnitScope_Global, 0, &preset, sizeof(preset));
    UInt32 enabled = 1;
    OSStatus reverbStatus = roomStatus ? roomStatus :
        AudioUnitSetProperty(unit, kAudioUnitProperty_UsesInternalReverb, kAudioUnitScope_Global, 0, &enabled, sizeof(enabled));
    os_log_info(OS_LOG_DEFAULT, "Film room %{public}d: room status %{public}d, reverb status %{public}d", room, roomStatus, reverbStatus);
    logMixerState(unit, output);
    size = sizeof(preset);
    OSStatus roomRead = AudioUnitGetProperty(unit, kAudioUnitProperty_ReverbRoomType, kAudioUnitScope_Global, 0, &preset, &size);
    size = sizeof(enabled);
    OSStatus reverbRead = AudioUnitGetProperty(unit, kAudioUnitProperty_UsesInternalReverb, kAudioUnitScope_Global, 0, &enabled, &size);
    publishResult(request, !roomStatus && !reverbStatus && !roomRead && !reverbRead &&
                  preset == (UInt32)room && enabled == 1 ? RoomApplied : RoomFailed);
    return status;
}

__attribute__((used, section("__DATA,__interpose")))
static const struct {
    __typeof__(&AudioUnitInitialize) replacement;
    __typeof__(&AudioUnitInitialize) original;
} filmRoomInterpose = { initializeMixer, AudioUnitInitialize };
