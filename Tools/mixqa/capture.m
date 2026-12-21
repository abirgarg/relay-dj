// Development helper, compiled in scratch. No device inputs, app control or files.
#import <AppKit/AppKit.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/HostTime.h>
#include <stdatomic.h>
#include <sys/stat.h>
#include <unistd.h>

static NSString *const bundle = @"com.algoriddim.djay-iphone-free";
static volatile sig_atomic_t done;
static void finish(int sig) { done = sig; }

static bool readProperty(AudioObjectID object, UInt32 selector, void *result, UInt32 size) {
    AudioObjectPropertyAddress addr = {selector, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    UInt32 actual = size;
    return !AudioObjectGetPropertyData(object, &addr, 0, NULL, &actual, result) && actual == size;
}

static bool matches(NSRunningApplication *app, AudioObjectID process) {
    pid_t pid;
    UInt32 input;
    CFStringRef identifier = NULL;
    if (app.terminated || ![app.bundleIdentifier isEqualToString:bundle] ||
        !readProperty(process, kAudioProcessPropertyPID, &pid, sizeof(pid)) || pid != app.processIdentifier ||
        !readProperty(process, kAudioProcessPropertyIsRunningInput, &input, sizeof(input)) || input ||
        !readProperty(process, kAudioProcessPropertyBundleID, &identifier, sizeof(identifier))) return false;
    return [CFBridgingRelease(identifier) isEqualToString:bundle];
}

// Single writer and single reader. Fail on lost frames instead of shortening the clock.
enum { capacity = 131072 };
static float ring[capacity][2];
static atomic_ullong written, consumed;
static atomic_bool invalid;
static UInt64 firstHost;
static double firstSample;

static OSStatus receive(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *data,
                        const AudioTimeStamp *time, AudioBufferList *output,
                        const AudioTimeStamp *outTime, void *context) {
    const UInt32 flags = kAudioTimeStampHostTimeValid | kAudioTimeStampSampleTimeValid;
    if (!data || !time || (time->mFlags & flags) != flags ||
        (data->mNumberBuffers != 1 && data->mNumberBuffers != 2)) {
        invalid = true;
        return noErr;
    }
    UInt64 cursor = written;
    if (!cursor) {
        firstHost = time->mHostTime;
        firstSample = time->mSampleTime;
    }
    UInt32 stride = 2 / data->mNumberBuffers;
    UInt32 frames = data->mBuffers[0].mDataByteSize / (stride * sizeof(float));
    if (!frames || cursor + frames - consumed > capacity ||
        fabs(time->mSampleTime - firstSample - cursor) > .5) {
        invalid = true;
        return noErr;
    }
    for (UInt32 i = 0; i < data->mNumberBuffers; i++) {
        AudioBuffer b = data->mBuffers[i];
        if (!b.mData || b.mNumberChannels != stride || b.mDataByteSize != frames*stride*sizeof(float)) {
            invalid = true;
            return noErr;
        }
    }
    float *left = data->mBuffers[0].mData;
    float *right = stride == 2 ? left+1 : data->mBuffers[1].mData;
    for (UInt32 j = 0; j < frames; j++) {
        ring[(cursor+j)%capacity][0] = left[stride*j];
        ring[(cursor+j)%capacity][1] = right[stride*j];
    }
    written = cursor+frames;
    return noErr;
}

static bool pump(NSRunningApplication *app, AudioObjectID process, int seconds, double rate) {
    double wall = NSDate.date.timeIntervalSince1970;
    UInt64 origin = AudioGetCurrentHostTime();
    double deadline = NSProcessInfo.processInfo.systemUptime + seconds;
    double nextCheck = 0, first = 0;
    if (puts("READY") < 0 || fflush(stdout)) return false;
    while (!done && !invalid) {
        @autoreleasepool {
            double now = NSProcessInfo.processInfo.systemUptime;
            if (now >= deadline) break;
            if (now >= nextCheck) {
                if (!matches(app, process)) return false;
                nextCheck = now+.2;
            }
            UInt64 count = written - consumed;
            if (!count) { usleep(5000); continue; }
            if (!first) {
                first = wall + ((double)AudioConvertHostTimeToNanos(firstHost) -
                                (double)AudioConvertHostTimeToNanos(origin)) / 1e9;
                if (printf("%.6f %.0f\n", first, rate) < 0) return false;
            }
            UInt64 offset = consumed % capacity;
            count = MIN(count, capacity-offset);
            if (fwrite(ring+offset, sizeof(ring[0]), count, stdout) != count || fflush(stdout)) return false;
            consumed += count;
        }
    }
    return !invalid && first && (!done || done == SIGUSR1) &&
           fabs(NSDate.date.timeIntervalSince1970-first-consumed/rate) < .25;
}

static bool tapDjay(int seconds) {
    NSArray *apps = [NSRunningApplication runningApplicationsWithBundleIdentifier:bundle];
    if (apps.count != 1) return false;
    NSRunningApplication *app = apps.firstObject;
    pid_t pid = app.processIdentifier;
    AudioObjectID process = 0, tap = 0, device = 0;
    AudioObjectPropertyAddress addr = {kAudioHardwarePropertyTranslatePIDToProcessObject,
                                       kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    UInt32 size = sizeof(process);
    if (pid <= 0 || AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, sizeof(pid), &pid,
                                               &size, &process) || !process || !matches(app, process)) return false;

    CATapDescription *desc = [[CATapDescription alloc] initStereoMixdownOfProcesses:@[@(process)]];
    desc.privateTap = YES;
    desc.exclusive = NO;
    desc.muteBehavior = CATapUnmuted;
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
    if (@available(macOS 26.0, *)) desc.processRestoreEnabled = NO;
#endif
    if (desc.exclusive || !desc.privateTap || ![desc.processes isEqual:@[@(process)]] ||
        AudioHardwareCreateProcessTap(desc, &tap)) return false;

    NSDictionary *config = @{
        @kAudioAggregateDeviceUIDKey: NSUUID.UUID.UUIDString,
        @kAudioAggregateDeviceNameKey: @"Relay mix QA (temporary)",
        @kAudioAggregateDeviceIsPrivateKey: @YES,
        @kAudioAggregateDeviceTapListKey: @[@{@kAudioSubTapUIDKey: desc.UUID.UUIDString}]
    };
    AudioStreamBasicDescription format = {0};
    AudioDeviceIOProcID callback = NULL;
    bool ok = false;
    if (readProperty(tap, kAudioTapPropertyFormat, &format, sizeof(format)) &&
        format.mFormatID == kAudioFormatLinearPCM && (format.mFormatFlags & kAudioFormatFlagIsFloat) &&
        format.mBitsPerChannel == 32 && format.mChannelsPerFrame == 2 &&
        (format.mSampleRate == 44100 || format.mSampleRate == 48000) &&
        !AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)config, &device)) {
        double rate;
        if (readProperty(device, kAudioDevicePropertyNominalSampleRate, &rate, sizeof(rate)) &&
            rate == format.mSampleRate && matches(app, process) &&
            !AudioDeviceCreateIOProcID(device, receive, NULL, &callback)) {
            if (!AudioDeviceStart(device, callback)) {
                ok = pump(app, process, seconds, rate);
                AudioDeviceStop(device, callback);
            }
            AudioDeviceDestroyIOProcID(device, callback);
        }
        AudioHardwareDestroyAggregateDevice(device);
    }
    AudioHardwareDestroyProcessTap(tap);
    return ok;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        struct stat pipe;
        if (argc != 3 || strcmp(argv[1], "--authorized-djay-audio") ||
            fstat(STDOUT_FILENO, &pipe) || !S_ISFIFO(pipe.st_mode)) return 2;
        int seconds = atoi(argv[2]);
        if (seconds < 1 || seconds > 1800) return 2;
        signal(SIGUSR1, finish);
        signal(SIGINT, finish);
        signal(SIGTERM, finish);
        signal(SIGPIPE, SIG_IGN);
        return tapDjay(seconds) ? 0 : 2;
    }
}
