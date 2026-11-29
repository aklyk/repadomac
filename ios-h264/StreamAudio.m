#import "StreamAudio.h"
#import <AudioUnit/AudioUnit.h>
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <mach/mach_time.h>
#import <pthread.h>

enum { AudioQueueDepth = 8, AudioFadeFrames = StreamAudioRate / 500 };

typedef struct {
    uint32_t timestamp;
    unsigned frames;
    int16_t samples[StreamAudioMaxFrames];
} AudioBlock;

@implementation StreamAudio {
    AudioUnit _unit;
    BOOL _sessionActive, _playing, _primed, _clockReady, _hasTimestamp;
    pthread_mutex_t _lock;
    AudioBlock _blocks[AudioQueueDepth];
    unsigned _first, _count, _offset, _queuedFrames, _startFrames;
    uint32_t _clockSource, _expectedTimestamp;
    double _clockTime, _outputLatency, _hostTickSeconds;
}

// Fade across genuine underruns to avoid hard waveform edges.
static void fade(int16_t *samples, unsigned count, BOOL in) {
    for (unsigned i = 0; i < count; i++) {
        int gain = in ? i : count - i - 1;
        samples[i] = (int)samples[i] * gain / (int)count;
    }
}

static OSStatus renderAudio(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                            UInt32 bus, UInt32 frames, AudioBufferList *buffers) {
    StreamAudio *player = (StreamAudio *)context;
    int16_t *output = buffers->mBuffers[0].mData;
    if (!output) return noErr;
    memset(output, 0, frames * sizeof(*output));
    // If the receiver is writing a packet, retry at the next hardware callback.
    if (pthread_mutex_trylock(&player->_lock)) return noErr;

    BOOL starting = !player->_primed && player->_queuedFrames >= player->_startFrames && player->_count;
    if (starting) player->_primed = YES;
    if (player->_primed) {
        if (player->_count) {
            double host = (time->mFlags & kAudioTimeStampHostTimeValid) ?
                time->mHostTime * player->_hostTickSeconds : CACurrentMediaTime();
            double playAt = host + player->_outputLatency;
            uint32_t source = player->_blocks[player->_first].timestamp + player->_offset;
            // Track the first sample actually sent to the audio device. The
            // video clock follows playback without skipping PCM to match it.
            if (player->_clockReady) {
                double due = player->_clockTime + (int32_t)(source - player->_clockSource) / (double)StreamAudioRate;
                playAt = due + MAX(-0.002, MIN(0.002, (playAt - due) * 0.1));
            }
            player->_clockSource = source;
            player->_clockTime = playAt;
            player->_clockReady = YES;
        }

        unsigned written = 0;
        while (written < frames && player->_count) {
            AudioBlock *block = &player->_blocks[player->_first];
            unsigned count = MIN(frames - written, block->frames - player->_offset);
            memcpy(output + written, block->samples + player->_offset, count * sizeof(*output));
            written += count;
            player->_offset += count;
            player->_queuedFrames -= count;
            if (player->_offset == block->frames) {
                player->_offset = 0;
                player->_first = (player->_first + 1) % AudioQueueDepth;
                player->_count--;
            }
        }
        if (starting) fade(output, MIN(written, AudioFadeFrames), YES);
        if (written < frames) {
            unsigned tail = MIN(written, AudioFadeFrames);
            fade(output + written - tail, tail, NO);
            player->_primed = player->_clockReady = NO;
            player->_startFrames = MIN(StreamAudioRate / 10, player->_startFrames + StreamAudioRate / 100);
        }
    }
    pthread_mutex_unlock(&player->_lock);
    return noErr;
}

- (id)init {
    if ((self = [super init])) {
        pthread_mutex_init(&_lock, NULL);
        mach_timebase_info_data_t timebase;
        mach_timebase_info(&timebase);
        _hostTickSeconds = (double)timebase.numer / timebase.denom / 1e9;
    }
    return self;
}

- (void)dealloc {
    [self setPlaying:NO bufferDuration:0];
    pthread_mutex_destroy(&_lock);
    [super dealloc];
}

- (void)setPlaying:(BOOL)playing bufferDuration:(NSTimeInterval)duration {
    if (playing && _unit) return;
    if (!playing) {
        pthread_mutex_lock(&_lock);
        _playing = _primed = _clockReady = _hasTimestamp = NO;
        _first = _count = _offset = _queuedFrames = 0;
        pthread_mutex_unlock(&_lock);
        if (_unit) {
            AudioOutputUnitStop(_unit);
            AudioUnitUninitialize(_unit);
            AudioComponentInstanceDispose(_unit);
            _unit = NULL;
        }
        if (_sessionActive) {
            [[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
            _sessionActive = NO;
        }
        return;
    }

    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *error = nil;
    if (![session setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionMixWithOthers error:&error]) {
        NSLog(@"H.264 audio category: %@", error);
        return;
    }
    [session setPreferredIOBufferDuration:0.01 error:nil];
    if (![session setActive:YES error:&error]) {
        NSLog(@"H.264 audio session: %@", error);
        return;
    }
    _sessionActive = YES;
    AudioComponentDescription description = {kAudioUnitType_Output, kAudioUnitSubType_RemoteIO,
        kAudioUnitManufacturer_Apple, 0, 0};
    AudioComponent component = AudioComponentFindNext(NULL, &description);
    OSStatus status = component ? AudioComponentInstanceNew(component, &_unit) : kAudio_ParamError;
    AudioStreamBasicDescription format = {StreamAudioRate, kAudioFormatLinearPCM,
        kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, 2, 1, 2, 1, 16, 0};
    if (!status) status = AudioUnitSetProperty(_unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
                                               &format, sizeof(format));
    AURenderCallbackStruct callback = {renderAudio, self};
    if (!status) status = AudioUnitSetProperty(_unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                                               &callback, sizeof(callback));
    if (!status) status = AudioUnitInitialize(_unit);
    if (!status) status = AudioOutputUnitStart(_unit);
    if (status) {
        NSLog(@"H.264 RemoteIO: %d", (int)status);
        [self setPlaying:NO bufferDuration:0];
        return;
    }
    pthread_mutex_lock(&_lock);
    _outputLatency = session.outputLatency;
    _startFrames = (unsigned)ceil(duration * StreamAudioRate);
    _playing = YES;
    pthread_mutex_unlock(&_lock);
}

- (void)enqueuePCM:(const void *)pcm frames:(unsigned)frames timestamp:(uint32_t)timestamp {
    if (!frames || frames > StreamAudioMaxFrames) return;
    pthread_mutex_lock(&_lock);
    if (_playing) {
        // A source restart or a long discontinuity begins a new playout
        // segment. Small timestamp differences never cut holes in the audio.
        int32_t gap = (int32_t)(timestamp - _expectedTimestamp);
        if (_hasTimestamp && (gap > StreamAudioRate / 20 || gap < -StreamAudioRate / 20)) {
            _first = _count = _offset = _queuedFrames = 0;
            _primed = _clockReady = NO;
        }
        _expectedTimestamp = timestamp + frames;
        _hasTimestamp = YES;

        while (_count && (_count == AudioQueueDepth || _queuedFrames + frames > StreamAudioRate / 5)) {
            _queuedFrames -= _blocks[_first].frames - _offset;
            _first = (_first + 1) % AudioQueueDepth;
            _count--;
            _offset = 0;
            _clockReady = NO;
        }
        AudioBlock *block = &_blocks[(_first + _count++) % AudioQueueDepth];
        block->timestamp = timestamp;
        block->frames = frames;
        memcpy(block->samples, pcm, frames * sizeof(int16_t));
        _queuedFrames += frames;
    }
    pthread_mutex_unlock(&_lock);
}

- (NSTimeInterval)presentationTime:(uint32_t)timestamp {
    pthread_mutex_lock(&_lock);
    double due = _clockReady ? _clockTime + (int32_t)(timestamp - _clockSource) / (double)StreamAudioRate : 0;
    pthread_mutex_unlock(&_lock);
    return due;
}
@end
