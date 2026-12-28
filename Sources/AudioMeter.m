#import "AudioMeter.h"
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <os/lock.h>
#import <stdatomic.h>
#import <math.h>

NSString *const AudioMeterUIDPrefix=@"com.skinjester.signal.meter.";
#define METER_CHANNELS 128

typedef struct {
    _Atomic float peak[METER_CHANNELS];
    _Atomic float rms[METER_CHANNELS];
    _Atomic uint32_t buffers;
    int channels;
} MeterState;

@interface OutputMeter:NSObject {
@public MeterState state;
}
@property(copy) NSString *key;
@property(copy) NSDictionary *config;
@property(strong) NSMutableArray<NSNumber *> *taps;
@property AudioObjectID aggregate;
@property AudioDeviceIOProcID io;
@property BOOL live;
@property int status;
@end
@implementation OutputMeter
@end

static dispatch_queue_t meterQueue;
static NSMutableDictionary<NSString *, OutputMeter *> *meters;
static os_unfair_lock liveLock=OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, OutputMeter *> *published;
static BOOL meterEnabled=NO;
static BOOL meterStopped=NO;
static NSDictionary *lastDesired;

static void meterInit(void){
    static dispatch_once_t once;
    dispatch_once(&once,^{
        meterQueue=dispatch_queue_create("signal.meter",DISPATCH_QUEUE_SERIAL);
        meters=[NSMutableDictionary new];
        published=[NSMutableDictionary new];
    });
}
static void publish(OutputMeter *m){
    os_unfair_lock_lock(&liveLock);published[m.key]=m;os_unfair_lock_unlock(&liveLock);
}
static void unpublish(NSString *key){
    os_unfair_lock_lock(&liveLock);[published removeObjectForKey:key];os_unfair_lock_unlock(&liveLock);
}
static void holdMax(_Atomic float *slot,float value){
    float current=atomic_load_explicit(slot,memory_order_relaxed);
    while(value>current && !atomic_compare_exchange_weak_explicit(slot,&current,value,memory_order_relaxed,memory_order_relaxed));
}
static void measure(MeterState *s,const AudioBufferList *in){
    if(!in)return;
    int channel=0;
    for(UInt32 b=0;b<in->mNumberBuffers;b++){
        const AudioBuffer *buf=&in->mBuffers[b];
        UInt32 n=buf->mNumberChannels;
        if(!n)continue;
        const float *data=buf->mData;
        UInt32 frames=data?buf->mDataByteSize/(sizeof(float)*n):0;
        if(frames){
            for(UInt32 c=0;c<n && channel+(int)c<s->channels;c++){
                float peak=0,sum=0;
                for(UInt32 f=0;f<frames;f++){
                    float v=data[f*n+c];
                    float a=fabsf(v);
                    if(a>peak)peak=a;
                    sum+=v*v;
                }
                if(!isfinite(peak))continue;
                holdMax(&s->peak[channel+c],peak);
                holdMax(&s->rms[channel+c],sqrtf(sum/frames));
            }
        }
        channel+=n;
    }
    atomic_fetch_add_explicit(&s->buffers,1,memory_order_relaxed);
}
static void destroyMeter(OutputMeter *m){
    m.live=NO;
    if(m.aggregate && m.io){
        AudioDeviceStop(m.aggregate,m.io);
        AudioDeviceDestroyIOProcID(m.aggregate,m.io);
        m.io=NULL;
    }
    if(m.aggregate){AudioHardwareDestroyAggregateDevice(m.aggregate);m.aggregate=0;}
    if(@available(macOS 14.2,*)){
        for(NSNumber *t in m.taps)AudioHardwareDestroyProcessTap(t.unsignedIntValue);
    }
    [m.taps removeAllObjects];
}
static OutputMeter *createMeter(NSString *key,NSDictionary *config){
    OutputMeter *m=[OutputMeter new];
    m.key=key;m.config=config;m.taps=[NSMutableArray new];
    m->state.channels=MIN(METER_CHANNELS,[config[@"channels"] intValue]);
    if(@available(macOS 14.2,*)){
        NSMutableArray *list=[NSMutableArray new];
        NSArray *processes=config[@"processes"];
        int streams=processes?1:[config[@"streams"] intValue];
        for(int i=0;i<streams;i++){
            CATapDescription *desc=processes?[[CATapDescription alloc] initStereoMixdownOfProcesses:processes]:[[CATapDescription alloc] initExcludingProcesses:@[] andDeviceUID:key withStream:i];
            desc.privateTap=YES;
            desc.muteBehavior=CATapUnmuted;
            desc.name=@"SIGNAL output meter";
            AudioObjectID tap=0;
            OSStatus s=AudioHardwareCreateProcessTap(desc,&tap);
            if(s!=noErr){m.status=s;destroyMeter(m);return m;}
            [m.taps addObject:@(tap)];
            AudioStreamBasicDescription format={0};UInt32 size=sizeof(format);
            AudioObjectPropertyAddress fa={kAudioTapPropertyFormat,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
            s=AudioObjectGetPropertyData(tap,&fa,0,NULL,&size,&format);
            if(s!=noErr || format.mFormatID!=kAudioFormatLinearPCM || !(format.mFormatFlags&kAudioFormatFlagIsFloat) || format.mBitsPerChannel!=32){
                m.status=s!=noErr?s:-1;destroyMeter(m);return m;
            }
            [list addObject:@{@kAudioSubTapUIDKey:desc.UUID.UUIDString,@kAudioSubTapDriftCompensationKey:@YES}];
        }
        NSDictionary *composition=@{
            @kAudioAggregateDeviceUIDKey:[AudioMeterUIDPrefix stringByAppendingString:NSUUID.UUID.UUIDString],
            @kAudioAggregateDeviceNameKey:@"SIGNAL output meter",
            @kAudioAggregateDeviceIsPrivateKey:@YES,
            @kAudioAggregateDeviceTapAutoStartKey:@NO,
            @kAudioAggregateDeviceTapListKey:list};
        AudioObjectID aggregate=0;
        OSStatus s=AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)composition,&aggregate);
        if(s!=noErr){m.status=s;destroyMeter(m);return m;}
        m.aggregate=aggregate;
        AudioDeviceIOProcID io=NULL;
        s=AudioDeviceCreateIOProcIDWithBlock(&io,aggregate,NULL,^(const AudioTimeStamp *now,const AudioBufferList *in,const AudioTimeStamp *inTime,AudioBufferList *out,const AudioTimeStamp *outTime){
            (void)now;(void)inTime;(void)out;(void)outTime;
            measure(&m->state,in);
        });
        if(s!=noErr){m.status=s;destroyMeter(m);return m;}
        m.io=io;
        s=AudioDeviceStart(aggregate,io);
        if(s!=noErr){m.status=s;destroyMeter(m);return m;}
        m.live=YES;
        return m;
    }
    m.status=-2;
    return m;
}
static void reconcile(void){
    NSDictionary *desired=(meterEnabled && !meterStopped)?(lastDesired?:@{}):@{};
    for(NSString *key in meters.allKeys){
        OutputMeter *m=meters[key];
        if(![desired[key] isEqual:m.config]){
            unpublish(key);destroyMeter(m);[meters removeObjectForKey:key];
        }
    }
    for(NSString *key in desired){
        if(meters[key])continue;
        OutputMeter *m=createMeter(key,desired[key]);
        meters[key]=m;publish(m);
    }
}
void AudioMeterSetEnabled(BOOL enabled){
    meterInit();
    dispatch_async(meterQueue,^{meterEnabled=enabled;reconcile();});
}
void AudioMeterSync(NSDictionary<NSString *, NSDictionary *> *desired){
    meterInit();
    NSDictionary *copy=[desired copy];
    dispatch_async(meterQueue,^{lastDesired=copy;reconcile();});
}
NSString *AudioMeterLevels(void){
    meterInit();
    os_unfair_lock_lock(&liveLock);
    NSArray<OutputMeter *> *all=published.allValues;
    os_unfair_lock_unlock(&liveLock);
    NSMutableDictionary *result=[NSMutableDictionary new];
    for(OutputMeter *m in all){
        MeterState *s=&m->state;
        NSMutableArray *peak=[NSMutableArray arrayWithCapacity:s->channels],*rms=[NSMutableArray arrayWithCapacity:s->channels];
        for(int c=0;c<s->channels;c++){
            float p=atomic_exchange_explicit(&s->peak[c],0,memory_order_relaxed);
            float r=atomic_exchange_explicit(&s->rms[c],0,memory_order_relaxed);
            [peak addObject:@(isfinite(p)?p:0)];
            [rms addObject:@(isfinite(r)?r:0)];
        }
        BOOL receiving=atomic_load_explicit(&s->buffers,memory_order_relaxed)>0;
        result[m.key]=@{@"peak":peak,@"rms":rms,@"status":@(m.status),@"receiving":receiving?@YES:@NO};
    }
    NSData *json=[NSJSONSerialization dataWithJSONObject:result options:0 error:nil];
    return json?[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]:@"{}";
}
void AudioMeterStop(void){
    meterInit();
    dispatch_semaphore_t done=dispatch_semaphore_create(0);
    dispatch_async(meterQueue,^{meterStopped=YES;reconcile();dispatch_semaphore_signal(done);});
    dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC));
}
