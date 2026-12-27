#import "Monitor.h"
#import "Clock.h"
#import <CoreAudio/CoreAudio.h>
#import <CoreMIDI/CoreMIDI.h>
#import <IOKit/IOKitLib.h>
#import <mach/mach.h>
#import <mach/mach_time.h>
#import <sys/resource.h>
#import <pthread.h>
#import <math.h>
static dispatch_queue_t worker;
static MIDIClientRef midiClient;
static MIDIPortRef midiPort;
static IONotificationPortRef usbPort;
static io_iterator_t arrivals, removals;
static NSMutableDictionary *audio, *usb, *midi;
static NSMutableArray *events;
static NSMutableArray *contexts;
static dispatch_source_t pressureSource;
static NSString *pressure=@"Unknown";
static double epoch, factor;
static BOOL initialized=NO, running=NO;
static host_cpu_load_info_data_t previousCPU;
static BOOL hasPreviousCPU=NO;
static double previousProc=0, previousProcTime=0, systemPeak=0;
static uint64_t eventSeq=0;
static int usbStatus=0, midiStatus=0, audioStatus=0;
static NSInteger lastThermal=-1;
static BOOL highCPU=NO;
static double now(void){return mach_absolute_time()*factor;}
static double elapsed(void){return now()-epoch;}
static void event(NSString *domain, NSString *device, NSString *kind, NSString *detail, BOOL warning){
    [events addObject:@{@"id":@(++eventSeq),@"time":@(elapsed()),@"domain":domain,@"device":device,@"kind":kind,@"detail":detail,@"warning":warning?@YES:@NO}];
    if(events.count>5000)[events removeObjectsInRange:NSMakeRange(0,events.count-5000)];
}
static AudioObjectPropertyAddress addr(AudioObjectPropertySelector selector, AudioObjectPropertyScope scope){
    return (AudioObjectPropertyAddress){selector,scope,kAudioObjectPropertyElementMain};
}
static BOOL audioGet(AudioObjectID d, AudioObjectPropertySelector s, AudioObjectPropertyScope scope,void *dst,UInt32 size){
    AudioObjectPropertyAddress a=addr(s,scope);
    return AudioObjectGetPropertyData(d,&a,0,NULL,&size,dst)==noErr;
}
static NSString *audioString(AudioObjectID d, AudioObjectPropertySelector s){
    CFStringRef v=NULL;
    if(audioGet(d,s,kAudioObjectPropertyScopeGlobal,&v,sizeof(v))&&v)return CFBridgingRelease(v);
    return nil;
}
static id audioUInt(AudioObjectID d, AudioObjectPropertySelector s, AudioObjectPropertyScope scope){
    UInt32 value=0;return audioGet(d,s,scope,&value,sizeof(value))?@(value):[NSNull null];
}
static id audioRate(AudioObjectID d){
    Float64 n=0;return audioGet(d,kAudioDevicePropertyNominalSampleRate,kAudioObjectPropertyScopeGlobal,&n,sizeof(n))?@(n):[NSNull null];
}
static id channels(AudioObjectID d,AudioObjectPropertyScope scope){
    AudioObjectPropertyAddress a=addr(kAudioDevicePropertyStreamConfiguration,scope);
    UInt32 n=0;if(AudioObjectGetPropertyDataSize(d,&a,0,NULL,&n)!=noErr||n<sizeof(UInt32))return [NSNull null];
    AudioBufferList *list=calloc(1,n);if(!list)return [NSNull null];
    OSStatus result=AudioObjectGetPropertyData(d,&a,0,NULL,&n,list);
    UInt32 count=0;if(result==noErr)for(UInt32 i=0;i<list->mNumberBuffers;i++)count+=list->mBuffers[i].mNumberChannels;
    free(list);return result==noErr?@(count):[NSNull null];
}
@interface AudioRecord:NSObject
@property AudioObjectID object;
@property(copy) NSString *key;
@property(strong) NSMutableDictionary *data;
@property(copy) AudioObjectPropertyListenerBlock listener;
@end
@implementation AudioRecord
@end
static void unregisterAudio(AudioRecord *rec){
    if(rec.listener){
        AudioObjectPropertyAddress a=addr(kAudioDeviceProcessorOverload,kAudioObjectPropertyScopeGlobal);
        AudioObjectRemovePropertyListenerBlock(rec.object,&a,worker,rec.listener);
        rec.listener=nil;
    }
}
static void refreshAudio(void){
    AudioObjectPropertyAddress a=addr(kAudioHardwarePropertyDevices,kAudioObjectPropertyScopeGlobal);
    UInt32 n=0;OSStatus status=AudioObjectGetPropertyDataSize(kAudioObjectSystemObject,&a,0,NULL,&n);
    if(status!=noErr){audioStatus=status;return;}
    AudioObjectID *ids=calloc(1,MAX(n,1));
    status=AudioObjectGetPropertyData(kAudioObjectSystemObject,&a,0,NULL,&n,ids);
    audioStatus=status;if(status!=noErr){free(ids);return;}
    NSMutableSet *seen=[NSMutableSet set];
    for(unsigned i=0;i<n/sizeof(*ids);i++){
        AudioObjectID d=ids[i];NSString *name=audioString(d,kAudioObjectPropertyName)?:@"Unknown device";
        NSString *key=audioString(d,kAudioDevicePropertyDeviceUID)?:[NSString stringWithFormat:@"object-%u",d];
        [seen addObject:key];AudioRecord *rec=audio[key];
        BOOL existed=rec!=nil;BOOL wasConnected=[rec.data[@"connected"] boolValue];
        if(!rec){rec=[AudioRecord new];rec.key=key;rec.data=[@{@"id":key,@"overloads":@0,@"connected":@YES} mutableCopy];audio[key]=rec;}
        BOOL changedObject=rec.object!=d;
        if(changedObject || !wasConnected){
            unregisterAudio(rec);rec.object=d;
            if(initialized)event(@"Audio",name,existed?@"Returned":@"Connected",@"CoreAudio device appeared",NO);
            AudioObjectPropertyAddress over=addr(kAudioDeviceProcessorOverload,kAudioObjectPropertyScopeGlobal);
            BOOL advertised=AudioObjectHasProperty(d,&over);
            __weak AudioRecord *weakRec=rec;
            AudioObjectPropertyListenerBlock b=^(UInt32 count,const AudioObjectPropertyAddress *properties){
                (void)count;(void)properties;AudioRecord *r=weakRec;
                if(!running||!r||r.object!=d||![r.data[@"connected"] boolValue])return;
                r.data[@"overloads"]=@([r.data[@"overloads"] unsignedLongLongValue]+1);
                NSMutableArray *times=[r.data[@"overloadTimes"] mutableCopy]?:[NSMutableArray new];
                double stamp=elapsed();[times addObject:@(stamp)];
                while(times.count && ([times[0] doubleValue]<stamp-60 || times.count>5000))[times removeObjectAtIndex:0];
                r.data[@"overloadTimes"]=times;
                event(@"Audio",r.data[@"name"]?:name,@"Overload",@"CoreAudio processor overload notification",YES);
            };
            OSStatus r=advertised?AudioObjectAddPropertyListenerBlock(d,&over,worker,b):-1;
            if(r==noErr)rec.listener=b;
            rec.data[@"listener"]=(r==noErr)?@YES:@NO;
        }
        NSMutableDictionary *v=rec.data;
        id rate=audioRate(d), buffer=audioUInt(d,kAudioDevicePropertyBufferFrameSize,kAudioObjectPropertyScopeGlobal);
        id active=audioUInt(d,kAudioDevicePropertyDeviceIsRunningSomewhere,kAudioObjectPropertyScopeGlobal);
        if(wasConnected&&initialized){
            if(v[@"rate"]&&![v[@"rate"] isEqual:rate]&&rate!=[NSNull null])event(@"Audio",name,@"Sample rate changed",[rate description],NO);
            if(v[@"buffer"]&&![v[@"buffer"] isEqual:buffer]&&buffer!=[NSNull null])event(@"Audio",name,@"Buffer changed",[buffer description],NO);
        }
        [v addEntriesFromDictionary:@{@"name":name,@"connected":@YES,@"rate":rate,@"buffer":buffer,@"active":active,
            @"alive":audioUInt(d,kAudioDevicePropertyDeviceIsAlive,kAudioObjectPropertyScopeGlobal),
            @"inputs":channels(d,kAudioObjectPropertyScopeInput),@"outputs":channels(d,kAudioObjectPropertyScopeOutput),
            @"latency":audioUInt(d,kAudioDevicePropertyLatency,kAudioObjectPropertyScopeOutput),
            @"safety":audioUInt(d,kAudioDevicePropertySafetyOffset,kAudioObjectPropertyScopeOutput)}];
    }
    free(ids);
    for(NSString *key in audio){
        AudioRecord *rec=audio[key];
        if(![seen containsObject:key]&&[rec.data[@"connected"] boolValue]){
            rec.data[@"connected"]=@NO;rec.data[@"active"]=@0;unregisterAudio(rec);
            event(@"Audio",rec.data[@"name"],@"Removed",@"CoreAudio device disappeared",YES);
        }
    }
}
@interface MidiRecord:NSObject {
@public pthread_mutex_t lock;SignalClock clock;
}
@property MIDIEndpointRef endpoint;
@property(copy) NSString *key;
@property(copy) NSString *name;
@property BOOL connected;
@property BOOL subscribed;
@property BOOL clockLive;
@property BOOL sawClock;
@property uint64_t previousMessages;
@property double previousTime;
@end
@implementation MidiRecord
-(instancetype)init{if((self=[super init]))pthread_mutex_init(&lock,NULL);return self;}
-(void)dealloc{pthread_mutex_destroy(&lock);}
@end
static void midiRead(const MIDIPacketList *list,void *ref,void *source){
    (void)ref;MidiRecord *r=(__bridge MidiRecord *)source;if(!r)return;
    pthread_mutex_lock(&r->lock);
    const MIDIPacket *p=&list->packet[0];
    for(UInt32 i=0;i<list->numPackets;i++){signal_midi_at(&r->clock,p->data,p->length,p->timeStamp*factor,now());p=MIDIPacketNext(p);}
    pthread_mutex_unlock(&r->lock);
}
static void midiNotify(const MIDINotification *n,void *r){(void)n;(void)r;}
static NSString *midiName(MIDIEndpointRef ep){
    CFStringRef name=NULL;if(MIDIObjectGetStringProperty(ep,kMIDIPropertyDisplayName,&name)==noErr&&name)return CFBridgingRelease(name);
    return @"Unnamed MIDI source";
}
static void refreshMIDI(void){
    if(midiStatus!=0)return;
    NSMutableSet *seen=[NSMutableSet set];
    for(ItemCount i=0;i<MIDIGetNumberOfSources();i++){
        MIDIEndpointRef ep=MIDIGetSource(i);if(!ep)continue;
        SInt32 uid=0;OSStatus status=MIDIObjectGetIntegerProperty(ep,kMIDIPropertyUniqueID,&uid);
        NSString *key=status==noErr&&uid!=0?[NSString stringWithFormat:@"uid-%d",uid]:[NSString stringWithFormat:@"ep-%u",ep];
        [seen addObject:key];MidiRecord *r=midi[key];
        if(!r||!r.connected||r.endpoint!=ep){
            BOOL existing=r!=nil;
            if(r&&r.connected){MIDIPortDisconnectSource(midiPort,r.endpoint);r.connected=NO;}
            r=[MidiRecord new];r.endpoint=ep;r.key=key;r.name=midiName(ep);r.connected=YES;r.previousTime=now();
            [contexts addObject:r];midi[key]=r;
            r.subscribed=MIDIPortConnectSource(midiPort,ep,(__bridge void *)r)==noErr;
            if(initialized)event(@"MIDI",r.name,existing?@"Returned":@"Connected",r.subscribed?@"Input source subscribed":@"Unable to subscribe",!r.subscribed);
        }
        r.name=midiName(ep);
    }
    for(NSString *key in midi){
        MidiRecord *r=midi[key];if(r.connected&&![seen containsObject:key]){
            MIDIPortDisconnectSource(midiPort,r.endpoint);r.connected=NO;
            event(@"MIDI",r.name,@"Removed",@"CoreMIDI source disappeared",YES);
        }
    }
}
static id prop(io_registry_entry_t d,CFStringRef k){
    CFTypeRef v=IORegistryEntryCreateCFProperty(d,k,kCFAllocatorDefault,0);return v?CFBridgingRelease(v):nil;
}
// IOKit properties are dynamically typed; only expose numeric values to the JSON consumer.
static NSNumber *usbNumber(io_registry_entry_t d,CFStringRef k){
    id v=prop(d,k);
    if(![v isKindOfClass:[NSNumber class]])return nil;
    return @([v longLongValue]);
}
static uint64_t registryID(io_registry_entry_t d){uint64_t n=0;IORegistryEntryGetRegistryEntryID(d,&n);return n;}
static NSString *usbKey(io_registry_entry_t d){
    return [NSString stringWithFormat:@"%llu",registryID(d)];
}
static NSString *usbName(io_registry_entry_t d){
    NSString *name=prop(d,CFSTR("USB Product Name"));
    if([name isKindOfClass:[NSString class]])return [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    io_name_t buf;if(IORegistryEntryGetName(d,buf)==KERN_SUCCESS)return [[NSString stringWithUTF8String:buf] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return @"USB device";
}
static NSString *usbParent(io_registry_entry_t d){
    io_registry_entry_t cur=0;
    if(IORegistryEntryGetParentEntry(d,kIOServicePlane,&cur)!=KERN_SUCCESS)return @"";
    while(cur){
        if(IOObjectConformsTo(cur,"IOUSBHostDevice")){NSString *result=usbKey(cur);IOObjectRelease(cur);return result;}
        io_registry_entry_t next=0;IORegistryEntryGetParentEntry(cur,kIOServicePlane,&next);IOObjectRelease(cur);cur=next;
    }return @"";
}
static void usbSeen(io_registry_entry_t d,BOOL initial){
    NSString *key=usbKey(d);NSMutableDictionary *r=usb[key];BOOL existed=r!=nil;BOOL was=[r[@"connected"] boolValue];
    if(!r){r=[@{@"id":key,@"events":@0,@"lastEvent":[NSNull null]} mutableCopy];usb[key]=r;}
    if(!was)r[@"observedSince"]=@(initial?0.0:elapsed());
    r[@"bcdUSB"]=usbNumber(d,CFSTR("bcdUSB"))?:[NSNull null];
    [r addEntriesFromDictionary:@{@"name":usbName(d),@"connected":@YES,@"parent":usbParent(d),@"speed":usbNumber(d,CFSTR("Device Speed"))?:[NSNull null],
        @"hub":([usbNumber(d,CFSTR("bDeviceClass")) intValue]==9)?@YES:@NO,@"location":usbNumber(d,CFSTR("locationID"))?:[NSNull null],
        @"vendor":usbNumber(d,CFSTR("idVendor"))?:[NSNull null],@"product":usbNumber(d,CFSTR("idProduct"))?:[NSNull null]}];
    if(!was&&!initial){r[@"events"]=@([r[@"events"] unsignedLongLongValue]+1);r[@"lastEvent"]=@(elapsed());event(@"USB",r[@"name"],existed?@"Returned":@"Attached",@"USB registry device appeared",NO);}
}
static void usbGone(io_registry_entry_t d){
    NSString *key=usbKey(d);NSMutableDictionary *r=usb[key];
    if(!r){r=[@{@"id":key,@"name":usbName(d),@"parent":@"",@"hub":@NO,@"speed":[NSNull null],@"location":[NSNull null],@"events":@0,@"connected":@YES} mutableCopy];usb[key]=r;}
    if(![r[@"connected"] boolValue])return;
    r[@"removedAt"]=@(elapsed());
    r[@"connected"]=@NO;r[@"events"]=@([r[@"events"] unsignedLongLongValue]+1);r[@"lastEvent"]=@(elapsed());
    event(@"USB",r[@"name"],@"Removed",@"USB registry device disappeared",YES);
}
static void usbAttach(void *ref,io_iterator_t it){
    (void)ref;io_object_t d;while((d=IOIteratorNext(it))){usbSeen(d,!initialized);IOObjectRelease(d);}
}
static void usbRemove(void *ref,io_iterator_t it){
    (void)ref;io_object_t d;while((d=IOIteratorNext(it))){if(initialized)usbGone(d);IOObjectRelease(d);}
}
static NSDictionary *systemMetrics(void){
    host_cpu_load_info_data_t cpu;mach_msg_type_number_t n=HOST_CPU_LOAD_INFO_COUNT;
    host_t host=mach_host_self();
    double percent=-1;
    if(host_statistics(host,HOST_CPU_LOAD_INFO,(host_info_t)&cpu,&n)==KERN_SUCCESS){
        if(hasPreviousCPU){uint64_t total=0,busy=0;for(int i=0;i<CPU_STATE_MAX;i++){uint32_t d=cpu.cpu_ticks[i]-previousCPU.cpu_ticks[i];total+=d;if(i!=CPU_STATE_IDLE)busy+=d;}if(total)percent=100.0*busy/total;}
        previousCPU=cpu;hasPreviousCPU=YES;
    }
    vm_statistics64_data_t vm;n=HOST_VM_INFO64_COUNT;id used=[NSNull null];
    if(host_statistics64(host,HOST_VM_INFO64,(host_info64_t)&vm,&n)==KERN_SUCCESS){
        vm_size_t page=0;host_page_size(host,&page);
        double bytes=(double)(vm.active_count+vm.wire_count+vm.compressor_page_count)*page;
        used=@(bytes/1073741824.0);
    }
    mach_port_deallocate(mach_task_self(),host);
    if(percent>=0)systemPeak=fmax(systemPeak,percent);
    struct rusage usage={0};getrusage(RUSAGE_SELF,&usage);
    double proc=usage.ru_utime.tv_sec+usage.ru_utime.tv_usec/1e6+usage.ru_stime.tv_sec+usage.ru_stime.tv_usec/1e6;
    double t=now(),own=previousProcTime>0&&t>previousProcTime?100*(proc-previousProc)/(t-previousProcTime):0;
    previousProc=proc;previousProcTime=t;
    task_vm_info_data_t task;n=TASK_VM_INFO_COUNT;id footprint=[NSNull null];
    if(task_info(mach_task_self(),TASK_VM_INFO,(task_info_t)&task,&n)==KERN_SUCCESS)footprint=@(task.phys_footprint/1048576.0);
    NSArray *thermalNames=@[@"Nominal",@"Fair",@"Serious",@"Critical"];
    NSInteger thermal=NSProcessInfo.processInfo.thermalState;
    if(lastThermal>=0 && thermal!=lastThermal && thermal>=0 && thermal<4)
        event(@"System",@"Thermal state",@"Changed",thermalNames[thermal],thermal>=2);
    lastThermal=thermal;
    if(percent>=90 && !highCPU){highCPU=YES;event(@"System",@"Processor",@"High utilization",@"System CPU reached 90% in the last sample; not proof of an audio deadline miss",YES);}
    else if(percent>=0 && percent<80 && highCPU){highCPU=NO;event(@"System",@"Processor",@"Utilization recovered",@"System CPU below 80%",NO);}
    return @{@"cpu":percent<0?[NSNull null]:@(percent),@"peak":@(systemPeak),@"memory":used,
        @"ram":@(NSProcessInfo.processInfo.physicalMemory/1073741824.0),@"pressure":pressure,@"thermal":thermal>=0&&thermal<4?thermalNames[thermal]:@"Unknown",
        @"ownCPU":@(own),@"ownMemory":footprint};
}
void SignalStart(void){
    if(worker)return;
    mach_timebase_info_data_t tb;mach_timebase_info(&tb);factor=(double)tb.numer/tb.denom/1e9;
    worker=dispatch_queue_create("signal.observation",DISPATCH_QUEUE_SERIAL);
    dispatch_sync(worker,^{
        epoch=now();running=YES;audio=[NSMutableDictionary new];midi=[NSMutableDictionary new];usb=[NSMutableDictionary new];events=[NSMutableArray new];contexts=[NSMutableArray new];
        midiStatus=MIDIClientCreate(CFSTR("SIGNAL observer"),midiNotify,NULL,&midiClient);
        if(!midiStatus)midiStatus=MIDIInputPortCreate(midiClient,CFSTR("SIGNAL input"),midiRead,NULL,&midiPort);
        refreshAudio();refreshMIDI();
        usbPort=IONotificationPortCreate(kIOMainPortDefault);
        if(usbPort){
            IONotificationPortSetDispatchQueue(usbPort,worker);
            usbStatus=IOServiceAddMatchingNotification(usbPort,kIOFirstMatchNotification,IOServiceMatching("IOUSBHostDevice"),usbAttach,NULL,&arrivals);
            if(!usbStatus)usbAttach(NULL,arrivals);
            int removalStatus=IOServiceAddMatchingNotification(usbPort,kIOTerminatedNotification,IOServiceMatching("IOUSBHostDevice"),usbRemove,NULL,&removals);
            if(!removalStatus)usbRemove(NULL,removals);else usbStatus=removalStatus;
        }else usbStatus=-1;
        pressureSource=dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE,0,DISPATCH_MEMORYPRESSURE_NORMAL|DISPATCH_MEMORYPRESSURE_WARN|DISPATCH_MEMORYPRESSURE_CRITICAL,worker);
        if(pressureSource){
            dispatch_source_set_event_handler(pressureSource,^{
                unsigned long p=dispatch_source_get_data(pressureSource);
                NSString *next=(p&DISPATCH_MEMORYPRESSURE_CRITICAL)?@"Critical":(p&DISPATCH_MEMORYPRESSURE_WARN)?@"Warning":@"Normal";
                if(![pressure isEqual:next])event(@"System",@"Memory",@"Pressure changed",next,![next isEqual:@"Normal"]);
                pressure=next;
            });dispatch_resume(pressureSource);
        }
        initialized=YES;
    });
}
NSString *SignalSnapshot(void){
    if(!worker)return @"{}";
    __block NSString *result=@"{}";
    dispatch_sync(worker,^{@autoreleasepool{
        if(!running)return;
        refreshAudio();refreshMIDI();
        NSMutableArray *a=[NSMutableArray new],*m=[NSMutableArray new],*u=[NSMutableArray new];
        for(AudioRecord *r in audio.allValues)[a addObject:[r.data copy]];
        double t=now();
        for(MidiRecord *r in midi.allValues){
            pthread_mutex_lock(&r->lock);SignalClock c=r->clock;pthread_mutex_unlock(&r->lock);
            double bpm=r.connected?signal_bpm(&c,t):0,jitter=r.connected?signal_jitter(&c,t):-1;
            double p95=r.connected?signal_jitter_p95(&c,t):-1;
            unsigned notes[SIGNAL_ACTIVITY_BINS],controls[SIGNAL_ACTIVITY_BINS];
            signal_activity(&c,t,notes,controls);
            NSMutableArray *noteBins=[NSMutableArray arrayWithCapacity:SIGNAL_ACTIVITY_BINS],*ccBins=[NSMutableArray arrayWithCapacity:SIGNAL_ACTIVITY_BINS];
            for(unsigned i=0;i<SIGNAL_ACTIVITY_BINS;i++){[noteBins addObject:@(notes[i])];[ccBins addObject:@(controls[i])];}
            double dt=t-r.previousTime;
            double rate=r.connected&&dt>0?(c.messages-r.previousMessages)/dt:0;
            r.previousTime=t;r.previousMessages=c.messages;
            if(bpm>0&&!r.clockLive){event(@"MIDI",r.name,r.sawClock?@"Clock returned":@"Clock acquired",@"Timestamped MIDI clock",NO);r.sawClock=YES;}
            if(r.clockLive && (c.stopped || !r.connected || (c.last>0 && t-c.last>fmax(.25,c.period*4)))){
                if(r.connected)event(@"MIDI",r.name,@"Clock idle",c.stopped?@"MIDI Stop received":@"No recent timestamped clock pulses; transport may be stopped",NO);
                r.clockLive=NO;
            }else if(bpm>0)r.clockLive=YES;
            [m addObject:@{@"id":r.key,@"name":r.name,@"connected":r.connected?@YES:@NO,@"subscribed":r.subscribed?@YES:@NO,@"rate":@(rate),
                @"bpm":bpm>0?@(bpm):[NSNull null],@"jitter":jitter>=0?@(jitter):[NSNull null],
                @"jitterP95":p95>=0?@(p95):[NSNull null],@"noteBins":noteBins,@"ccBins":ccBins,@"clockSeen":r.sawClock?@YES:@NO,@"clockStopped":c.stopped?@YES:@NO,@"messages":@(c.messages),@"clocks":@(c.clocks),@"missingTimestamp":@(c.missingTimestamp),@"coincident":@(c.coincident)}];
        }
        // Keep registry instances for topology and raw events. Group removals by model and port.
        double observed=elapsed();
        NSMutableDictionary *counts=[NSMutableDictionary new];
        for(NSMutableDictionary *r in usb.allValues){
            NSString *group=r[@"id"];
            if([r[@"location"] isKindOfClass:[NSNumber class]] && [r[@"location"] longLongValue]!=0 &&
               [r[@"vendor"] isKindOfClass:[NSNumber class]] && [r[@"product"] isKindOfClass:[NSNumber class]]){
                group=[NSString stringWithFormat:@"port-%@-%@-%@",r[@"location"],r[@"vendor"],r[@"product"]];
            }
            r[@"portKey"]=group;
            if(r[@"removedAt"])counts[group]=@([counts[group] integerValue]+1);
        }
        for(NSDictionary *r in usb.allValues){
            NSMutableDictionary *entry=[r mutableCopy];
            NSInteger drops=[counts[r[@"portKey"]] integerValue];
            entry[@"disconnects"]=@(drops);
            if(!usbStatus && observed>=60)entry[@"disconnectsPerHour"]=@(3600.0*drops/observed);
            double stop=r[@"removedAt"]?[r[@"removedAt"] doubleValue]:observed;
            if(r[@"observedSince"])entry[@"observedSeconds"]=@(fmax(0,stop-[r[@"observedSince"] doubleValue]));
            [u addObject:entry];
        }
        NSDictionary *sys=systemMetrics();
        NSDictionary *snapshot=@{@"time":@(elapsed()),@"system":sys,@"audio":a,@"midi":m,@"usb":u,@"events":[events copy],
            @"audioStatus":@(audioStatus),@"midiStatus":@(midiStatus),@"usbStatus":@(usbStatus)};
        NSError *serializationError=nil;
        NSData *json=[NSJSONSerialization dataWithJSONObject:snapshot options:0 error:&serializationError];
        if(!json)NSLog(@"SIGNAL snapshot serialization failed: %@",serializationError);
        if(json)result=[[NSString alloc]initWithData:json encoding:NSUTF8StringEncoding]?:@"{}";
    }});return result;
}
void SignalStop(void){
    if(!worker)return;
    dispatch_sync(worker,^{
        running=NO;initialized=NO;
        for(AudioRecord *r in audio.allValues)unregisterAudio(r);
        if(midiPort){MIDIPortDispose(midiPort);midiPort=0;}if(midiClient){MIDIClientDispose(midiClient);midiClient=0;}
        if(pressureSource)dispatch_source_cancel(pressureSource);
        if(usbPort){IONotificationPortDestroy(usbPort);usbPort=NULL;}
        if(arrivals)IOObjectRelease(arrivals);if(removals)IOObjectRelease(removals);
    });
}

