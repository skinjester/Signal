#import "Monitor.h"
#import "AudioMeter.h"
#import "Clock.h"
#import <CoreAudio/CoreAudio.h>
#import <CoreMIDI/CoreMIDI.h>
#import <IOKit/IOKitLib.h>
#import <mach/mach.h>
#import <mach/mach_time.h>
#import <sys/resource.h>
#import <sys/sysctl.h>
#import <libproc.h>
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
static NSMutableDictionary<NSNumber *, NSNumber *> *previousAppCPU;
static NSMutableDictionary<NSNumber *, NSNumber *> *previousAppWakeups;
static NSMutableDictionary<NSString *, NSMutableArray<NSNumber *> *> *appCPUHistory;
static double previousAppSample=0;
static uint64_t eventSeq=0;
static int usbStatus=0, midiStatus=0, audioStatus=0;
static NSMutableDictionary<NSString *, NSNumber *> *usbDisconnects;
static NSInteger lastThermal=-1;
static BOOL highCPU=NO;
static double now(void){return mach_absolute_time()*factor;}
static double elapsed(void){return now()-epoch;}
static void event(NSString *domain, NSString *device, NSString *kind, NSString *detail, BOOL warning){
    [events addObject:@{@"id":@(++eventSeq),@"time":@([[NSDate date] timeIntervalSince1970]),@"domain":domain,@"device":device,@"kind":kind,@"detail":detail,@"warning":warning?@YES:@NO}];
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
static NSString *outputElementName(AudioObjectID d,UInt32 element){
    AudioObjectPropertyAddress a={kAudioObjectPropertyElementName,kAudioObjectPropertyScopeOutput,element};
    CFStringRef v=NULL;UInt32 n=sizeof(v);
    if(AudioObjectGetPropertyData(d,&a,0,NULL,&n,&v)!=noErr || !v)return nil;
    NSString *name=[(NSString *)CFBridgingRelease(v) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if(!name.length || [name isEqualToString:[NSString stringWithFormat:@"%u",element]])return nil;
    return name;
}
static NSArray<NSString *> *outputPorts(AudioObjectID d,int count){
    NSMutableArray *ports=[NSMutableArray arrayWithCapacity:MAX(count,0)];
    for(int i=1;i<=count;i++){
        NSString *name=outputElementName(d,i);
        if(!name){
            if(count==2)name=i==1?@"Out L":@"Out R";
            else name=[NSString stringWithFormat:@"Out %d",i];
        }
        [ports addObject:name];
    }
    return ports;
}
static int outputStreamCount(AudioObjectID d){
    AudioObjectPropertyAddress a=addr(kAudioDevicePropertyStreams,kAudioObjectPropertyScopeOutput);
    UInt32 n=0;
    return AudioObjectGetPropertyDataSize(d,&a,0,NULL,&n)==noErr?(int)(n/sizeof(AudioStreamID)):0;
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
static NSString *applicationName(pid_t pid);
static NSArray *instruments;
static NSDictionary<NSString *, NSDictionary *> *appGroups;
static NSArray *audioInstruments(NSMutableDictionary *metered){
    AudioObjectPropertyAddress a=addr(kAudioHardwarePropertyProcessObjectList,kAudioObjectPropertyScopeGlobal);
    UInt32 n=0;
    if(AudioObjectGetPropertyDataSize(kAudioObjectSystemObject,&a,0,NULL,&n)!=noErr)return nil;
    if(!n)return @[];
    AudioObjectID *ids=calloc(1,n);
    if(!ids)return nil;
    if(AudioObjectGetPropertyData(kAudioObjectSystemObject,&a,0,NULL,&n,ids)!=noErr){free(ids);return nil;}
    NSMutableDictionary<NSString *, NSMutableDictionary *> *found=[NSMutableDictionary new];
    pid_t self=getpid();
    for(UInt32 i=0;i<n/sizeof(*ids);i++){
        AudioObjectID p=ids[i];
        UInt32 out=0;pid_t pid=0;
        if(!audioGet(p,kAudioProcessPropertyIsRunningOutput,kAudioObjectPropertyScopeGlobal,&out,sizeof(out)) || !out)continue;
        if(!audioGet(p,kAudioProcessPropertyPID,kAudioObjectPropertyScopeGlobal,&pid,sizeof(pid)) || pid<=0 || pid==self)continue;
        NSString *name=applicationName(pid);
        NSMutableDictionary *entry=found[name];
        if(!entry){entry=[@{@"name":name,@"processes":[NSMutableArray new],@"devices":[NSMutableArray new],@"outputs":[NSMutableDictionary new]} mutableCopy];found[name]=entry;}
        [entry[@"processes"] addObject:@(p)];
        AudioObjectPropertyAddress da=addr(kAudioProcessPropertyDevices,kAudioObjectPropertyScopeOutput);
        UInt32 dn=0;
        if(AudioObjectGetPropertyDataSize(p,&da,0,NULL,&dn)==noErr && dn){
            AudioObjectID *devices=calloc(1,dn);
            if(devices && AudioObjectGetPropertyData(p,&da,0,NULL,&dn,devices)==noErr){
                for(UInt32 j=0;j<dn/sizeof(*devices);j++){
                    NSString *device=audioString(devices[j],kAudioObjectPropertyName);
                    if(device && ![entry[@"devices"] containsObject:device])[entry[@"devices"] addObject:device];
                    AudioObjectID d=devices[j];
                    NSString *uid=audioString(d,kAudioDevicePropertyDeviceUID);
                    if(!uid || [uid hasPrefix:AudioMeterUIDPrefix])continue;
                    NSMutableDictionary *output=entry[@"outputs"][uid];
                    if(!output){
                        int streams=outputStreamCount(d);
                        if(streams<=0)continue;
                        UInt32 stereo[2]={1,2};
                        if(!audioGet(d,kAudioDevicePropertyPreferredChannelsForStereo,kAudioObjectPropertyScopeOutput,stereo,sizeof(stereo))){stereo[0]=1;stereo[1]=2;}
                        output=[@{@"uid":uid,@"streams":@(streams),@"rate":audioRate(d),@"left":@(stereo[0]),@"right":@(stereo[1]),@"processes":[NSMutableArray new]} mutableCopy];
                        entry[@"outputs"][uid]=output;
                    }
                    if(![output[@"processes"] containsObject:@(p)])[output[@"processes"] addObject:@(p)];
                }
            }
            free(devices);
        }
    }
    free(ids);
    NSMutableArray *rows=[NSMutableArray new];
    for(NSString *name in [found.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)]){
        NSMutableDictionary *entry=found[name];
        NSString *key=[@"app:" stringByAppendingString:name];
        NSArray *processes=[entry[@"processes"] sortedArrayUsingSelector:@selector(compare:)];
        NSMutableArray *outputs=[NSMutableArray new];
        NSDictionary *byUID=entry[@"outputs"];
        for(NSString *uid in [byUID.allKeys sortedArrayUsingSelector:@selector(compare:)]){
            NSMutableDictionary *output=byUID[uid];
            output[@"processes"]=[output[@"processes"] sortedArrayUsingSelector:@selector(compare:)];
            [outputs addObject:[output copy]];
        }
        metered[key]=@{@"processes":processes,@"channels":@2,@"outputs":[outputs copy]};
        [rows addObject:@{@"id":key,@"name":name,@"devices":[entry[@"devices"] copy]}];
    }
    return rows;
}
static NSMutableDictionary<NSString *, NSMutableDictionary *> *instrumentLog;
static NSString *deviceList(NSArray *devices){
    return devices.count?[devices componentsJoinedByString:@", "]:@"an unknown output";
}
static void logInstruments(NSArray *rows){
    double t=now();
    if(!instrumentLog){
        instrumentLog=[NSMutableDictionary new];
        for(NSDictionary *row in rows){
            NSArray *devices=[row[@"devices"] sortedArrayUsingSelector:@selector(compare:)];
            instrumentLog[row[@"name"]]=[@{@"since":@(t),@"seen":@(t),@"devices":devices,@"logged":@YES} mutableCopy];
        }
        return;
    }
    NSString *hiddenJSON=[NSUserDefaults.standardUserDefaults stringForKey:@"signal.hiddenInstruments"];
    id hiddenList=hiddenJSON?[NSJSONSerialization JSONObjectWithData:[hiddenJSON dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil]:nil;
    NSSet *hidden=[hiddenList isKindOfClass:[NSArray class]]?[NSSet setWithArray:hiddenList]:[NSSet set];
    NSMutableSet *present=[NSMutableSet new];
    for(NSDictionary *row in rows){
        NSString *name=row[@"name"];
        NSArray *devices=[row[@"devices"] sortedArrayUsingSelector:@selector(compare:)];
        [present addObject:name];
        NSMutableDictionary *state=instrumentLog[name];
        if(!state){state=[@{@"since":@(t),@"seen":@(t),@"devices":devices,@"logged":@NO} mutableCopy];instrumentLog[name]=state;}
        state[@"seen"]=@(t);
        BOOL visible=![hidden containsObject:name];
        if(![state[@"logged"] boolValue]){
            state[@"devices"]=devices;
            if(t-[state[@"since"] doubleValue]>=2){
                state[@"logged"]=@YES;
                if(visible)event(@"Audio",name,@"Started output",[@"Sending audio to " stringByAppendingString:deviceList(devices)],NO);
            }
            continue;
        }
        NSArray *previous=state[@"devices"];
        if(!devices.count || [devices isEqual:previous]){[state removeObjectForKey:@"pending"];continue;}
        if(![state[@"pending"] isEqual:devices]){state[@"pending"]=devices;state[@"pendingSince"]=@(t);continue;}
        if(t-[state[@"pendingSince"] doubleValue]>=2){
            state[@"devices"]=devices;[state removeObjectForKey:@"pending"];
            if(visible && previous.count)event(@"Audio",name,@"Output changed",[NSString stringWithFormat:@"%@ → %@",deviceList(previous),deviceList(devices)],NO);
        }
    }
    for(NSString *name in instrumentLog.allKeys){
        if([present containsObject:name])continue;
        NSDictionary *state=instrumentLog[name];
        if(![state[@"logged"] boolValue]){[instrumentLog removeObjectForKey:name];continue;}
        if(t-[state[@"seen"] doubleValue]<5)continue;
        if(![hidden containsObject:name])event(@"Audio",name,@"Stopped output",[@"No longer sending audio to " stringByAppendingString:deviceList(state[@"devices"])],NO);
        [instrumentLog removeObjectForKey:name];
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
    NSMutableDictionary *metered=[NSMutableDictionary new];
    for(unsigned i=0;i<n/sizeof(*ids);i++){
        AudioObjectID d=ids[i];NSString *name=audioString(d,kAudioObjectPropertyName)?:@"Unknown device";
        NSString *uid=audioString(d,kAudioDevicePropertyDeviceUID);
        if([uid hasPrefix:AudioMeterUIDPrefix])continue;
        NSString *key=uid?:[NSString stringWithFormat:@"object-%u",d];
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
        id outputs=channels(d,kAudioObjectPropertyScopeOutput);
        int outputCount=[outputs isKindOfClass:[NSNumber class]]?[outputs intValue]:0;
        if(changedObject || !wasConnected || !v[@"outputPorts"] || [v[@"outputPorts"] count]!=(NSUInteger)outputCount)v[@"outputPorts"]=outputPorts(d,outputCount);
        if(uid && outputCount>0 && [active isEqual:@1]){
            int streams=outputStreamCount(d);
            if(streams>0)metered[uid]=@{@"streams":@(streams),@"channels":@(outputCount),@"rate":rate};
        }
        [v addEntriesFromDictionary:@{@"name":name,@"connected":@YES,@"rate":rate,@"buffer":buffer,@"active":active,
            @"alive":audioUInt(d,kAudioDevicePropertyDeviceIsAlive,kAudioObjectPropertyScopeGlobal),
            @"inputs":channels(d,kAudioObjectPropertyScopeInput),@"outputs":outputs,
            @"latency":audioUInt(d,kAudioDevicePropertyLatency,kAudioObjectPropertyScopeOutput),
            @"safety":audioUInt(d,kAudioDevicePropertySafetyOffset,kAudioObjectPropertyScopeOutput)}];
    }
    free(ids);
    NSArray *found=audioInstruments(metered);
    if(found)logInstruments(found);
    instruments=found?:@[];
    AudioMeterSync(metered);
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
@property double lastBPM;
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
static NSString *usbManufacturer(io_registry_entry_t d){
    NSString *name=prop(d,CFSTR("USB Vendor Name"));
    if(![name isKindOfClass:[NSString class]])name=prop(d,CFSTR("kUSBVendorString"));
    if(![name isKindOfClass:[NSString class]])return nil;
    NSString *trimmed=[name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return trimmed.length?trimmed:nil;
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
    [r addEntriesFromDictionary:@{@"name":usbName(d),@"manufacturer":usbManufacturer(d)?:[NSNull null],@"connected":@YES,@"parent":usbParent(d),@"speed":usbNumber(d,CFSTR("Device Speed"))?:[NSNull null],
        @"hub":([usbNumber(d,CFSTR("bDeviceClass")) intValue]==9)?@YES:@NO,@"location":usbNumber(d,CFSTR("locationID"))?:[NSNull null],
        @"vendor":usbNumber(d,CFSTR("idVendor"))?:[NSNull null],@"product":usbNumber(d,CFSTR("idProduct"))?:[NSNull null]}];
    if(!was&&!initial){r[@"events"]=@([r[@"events"] unsignedLongLongValue]+1);r[@"lastEvent"]=@(elapsed());event(@"USB",r[@"name"],existed?@"Returned":@"Attached",@"USB registry device appeared",NO);}
}
static NSString *usbPortKey(NSDictionary *r){
    if([r[@"location"] isKindOfClass:[NSNumber class]] && [r[@"location"] longLongValue]!=0 &&
       [r[@"vendor"] isKindOfClass:[NSNumber class]] && [r[@"product"] isKindOfClass:[NSNumber class]]){
        return [NSString stringWithFormat:@"port-%@-%@-%@",r[@"location"],r[@"vendor"],r[@"product"]];
    }
    return r[@"id"]?:@"";
}
static void usbGone(io_registry_entry_t d){
    NSString *key=usbKey(d);NSMutableDictionary *r=usb[key];
    if(!r){r=[@{@"id":key,@"name":usbName(d),@"manufacturer":usbManufacturer(d)?:[NSNull null],@"parent":@"",@"hub":@NO,@"speed":[NSNull null],@"location":[NSNull null],@"events":@0,@"connected":@YES} mutableCopy];usb[key]=r;}
    if(![r[@"connected"] boolValue])return;
    r[@"removedAt"]=@(elapsed());
    r[@"connected"]=@NO;r[@"events"]=@([r[@"events"] unsignedLongLongValue]+1);r[@"lastEvent"]=@(elapsed());
    NSString *group=usbPortKey(r);
    usbDisconnects[group]=@([usbDisconnects[group] integerValue]+1);
    event(@"USB",r[@"name"],@"Removed",@"USB registry device disappeared",YES);
}
static void usbAttach(void *ref,io_iterator_t it){
    (void)ref;io_object_t d;while((d=IOIteratorNext(it))){usbSeen(d,!initialized);IOObjectRelease(d);}
}
static void usbRemove(void *ref,io_iterator_t it){
    (void)ref;io_object_t d;while((d=IOIteratorNext(it))){if(initialized)usbGone(d);IOObjectRelease(d);}
}
static int sysctlInt(const char *name){
    int value=0;size_t size=sizeof(value);
    return sysctlbyname(name,&value,&size,NULL,0)==0?value:0;
}
static NSString *pressureName(void){
    int level=sysctlInt("kern.memorystatus_vm_pressure_level");
    if(level>=4)return @"Critical";
    if(level>=2)return @"Warning";
    if(level>=1)return @"Normal";
    return pressure;
}
static NSString *applicationName(pid_t pid){
    char path[PROC_PIDPATHINFO_MAXSIZE]={0};
    if(proc_pidpath(pid,path,sizeof(path))>0){
        NSString *value=@(path);
        NSRange marker=[value rangeOfString:@".app/"];
        if(marker.location!=NSNotFound){
            NSString *bundle=[value substringToIndex:NSMaxRange(marker)-1];
            NSString *name=bundle.lastPathComponent.stringByDeletingPathExtension;
            if(name.length)return name;
        }
    }
    char name[64]={0};
    if(proc_name(pid,name,sizeof(name))>0&&name[0])return @(name);
    return [NSString stringWithFormat:@"pid %d",pid];
}
static NSArray *applicationMetrics(void){
    int capacity=proc_listallpids(NULL,0);
    if(capacity<=0)return @[];
    pid_t *pids=calloc((size_t)capacity+32,sizeof(pid_t));
    if(!pids)return @[];
    int count=proc_listallpids(pids,(capacity+32)*(int)sizeof(pid_t));
    double t=now(), dt=previousAppSample>0?t-previousAppSample:0;
    NSMutableDictionary<NSNumber *, NSNumber *> *next=[NSMutableDictionary new];
    NSMutableDictionary<NSNumber *, NSNumber *> *nextWakeups=[NSMutableDictionary new];
    NSMutableDictionary<NSString *, NSMutableDictionary *> *groups=[NSMutableDictionary new];
    double wall=[[NSDate date] timeIntervalSince1970];
    for(int i=0;i<count;i++){
        pid_t pid=pids[i];
        if(pid<=0)continue;
        struct proc_taskinfo info={0};
        if(proc_pidinfo(pid,PROC_PIDTASKINFO,0,&info,sizeof(info))!=sizeof(info))continue;
        uint64_t used=info.pti_total_user+info.pti_total_system;
        next[@(pid)]=@(used);
        NSString *name=applicationName(pid);
        NSMutableDictionary *group=groups[name];
        if(!group){group=[@{@"name":name,@"cpu":@0.0,@"memory":@0.0,@"cpuTime":@0.0,@"threads":@0,@"started":@0.0,@"wakeups":@0.0,@"sampled":@NO,@"wakeSampled":@NO} mutableCopy];groups[name]=group;}
        struct rusage_info_v2 usage={0};
        double footprint=info.pti_resident_size/1048576.0;
        uint64_t idleWakeups=0;
        if(proc_pid_rusage(pid,RUSAGE_INFO_V2,(rusage_info_t)&usage)==0){
            footprint=usage.ri_phys_footprint/1048576.0;
            idleWakeups=usage.ri_pkg_idle_wkups+usage.ri_interrupt_wkups;
        }
        nextWakeups[@(pid)]=@(idleWakeups);
        group[@"memory"]=@([group[@"memory"] doubleValue]+footprint);
        group[@"cpuTime"]=@([group[@"cpuTime"] doubleValue]+used*factor);
        group[@"threads"]=@([group[@"threads"] intValue]+info.pti_threadnum);
        struct proc_bsdinfo bsd={0};
        if(proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&bsd,sizeof(bsd))==sizeof(bsd)){
            double started=(double)bsd.pbi_start_tvsec+bsd.pbi_start_tvusec/1000000.0;
            double previousStart=[group[@"started"] doubleValue];
            if(started>0 && (previousStart<=0 || started<previousStart))group[@"started"]=@(started);
        }
        NSNumber *before=previousAppCPU[@(pid)];
        if(before && dt>0 && used>=before.unsignedLongLongValue){
            double percent=100.0*((used-before.unsignedLongLongValue)*factor)/dt;
            group[@"cpu"]=@([group[@"cpu"] doubleValue]+percent);
            group[@"sampled"]=@YES;
        }
        NSNumber *wakeBefore=previousAppWakeups[@(pid)];
        if(wakeBefore && dt>0 && idleWakeups>=wakeBefore.unsignedLongLongValue){
            group[@"wakeups"]=@([group[@"wakeups"] doubleValue]+(idleWakeups-wakeBefore.unsignedLongLongValue)/dt);
            group[@"wakeSampled"]=@YES;
        }
    }
    free(pids);
    previousAppCPU=next;previousAppWakeups=nextWakeups;previousAppSample=t;
    appGroups=groups;
    double cores=MAX(1.0,(double)NSProcessInfo.processInfo.processorCount);
    NSMutableArray *rows=[NSMutableArray new];
    NSMutableSet *seen=[NSMutableSet new];
    for(NSMutableDictionary *group in groups.allValues){
        double cpu=[group[@"cpu"] doubleValue], memory=[group[@"memory"] doubleValue];
        if(cpu<0.5 && memory<150)continue;
        NSString *name=group[@"name"];
        [seen addObject:name];
        NSMutableArray *history=appCPUHistory[name]?:[NSMutableArray new];
        if([group[@"sampled"] boolValue])[history addObject:@(cpu)];
        while(history.count>60)[history removeObjectAtIndex:0];
        appCPUHistory[name]=history;
        double peak=-1;
        for(NSNumber *sample in history)peak=MAX(peak,sample.doubleValue);
        double started=[group[@"started"] doubleValue];
        [rows addObject:@{
            @"name":name,
            @"cpu":[group[@"sampled"] boolValue]?@(cpu/cores):[NSNull null],
            @"memory":@(memory),
            @"peak":peak>=0?@(peak/cores):[NSNull null],
            @"cpuTime":group[@"cpuTime"],
            @"threads":group[@"threads"],
            @"running":started>0?@(MAX(0,wall-started)):[NSNull null],
            @"wakeups":[group[@"wakeSampled"] boolValue]?group[@"wakeups"]:[NSNull null]
        }];
    }
    for(NSString *name in appCPUHistory.allKeys){if(![seen containsObject:name])[appCPUHistory removeObjectForKey:name];}
    [rows sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b){
        double ac=[a[@"cpu"] isKindOfClass:[NSNumber class]]?[a[@"cpu"] doubleValue]:-1;
        double bc=[b[@"cpu"] isKindOfClass:[NSNumber class]]?[b[@"cpu"] doubleValue]:-1;
        if(ac!=bc)return ac>bc?NSOrderedAscending:NSOrderedDescending;
        double am=[a[@"memory"] doubleValue], bm=[b[@"memory"] doubleValue];
        if(am!=bm)return am>bm?NSOrderedAscending:NSOrderedDescending;
        return [a[@"name"] compare:b[@"name"]];
    }];
    if(rows.count>10)[rows removeObjectsInRange:NSMakeRange(10, rows.count-10)];
    return rows;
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
    pressure=pressureName();
    struct xsw_usage swap={0};size_t swapSize=sizeof(swap);
    id swapUsed=[NSNull null], swapTotal=[NSNull null];
    if(sysctlbyname("vm.swapusage",&swap,&swapSize,NULL,0)==0){
        swapUsed=@(swap.xsu_used/1048576.0);
        swapTotal=@(swap.xsu_total/1048576.0);
    }
    int cores=(int)NSProcessInfo.processInfo.processorCount;
    int physical=sysctlInt("hw.physicalcpu");
    int performance=sysctlInt("hw.perflevel0.physicalcpu");
    int efficiency=sysctlInt("hw.perflevel1.physicalcpu");
    return @{@"cpu":percent<0?[NSNull null]:@(percent),@"peak":@(systemPeak),@"memory":used,
        @"ram":@(NSProcessInfo.processInfo.physicalMemory/1073741824.0),@"pressure":pressure,@"thermal":thermal>=0&&thermal<4?thermalNames[thermal]:@"Unknown",
        @"ownCPU":@(own/MAX(1,cores)),@"ownMemory":footprint,@"cores":@(cores),@"physicalCores":@(physical>0?physical:cores),
        @"performanceCores":@(performance),@"efficiencyCores":@(efficiency),
        @"swapUsed":swapUsed,@"swapTotal":swapTotal,@"applications":applicationMetrics()};
}
void SignalStart(void){
    if(worker)return;
    mach_timebase_info_data_t tb;mach_timebase_info(&tb);factor=(double)tb.numer/tb.denom/1e9;
    worker=dispatch_queue_create("signal.observation",DISPATCH_QUEUE_SERIAL);
    dispatch_sync(worker,^{
        epoch=now();running=YES;audio=[NSMutableDictionary new];midi=[NSMutableDictionary new];usb=[NSMutableDictionary new];events=[NSMutableArray new];contexts=[NSMutableArray new];
        previousAppCPU=[NSMutableDictionary new];previousAppWakeups=[NSMutableDictionary new];appCPUHistory=[NSMutableDictionary new];usbDisconnects=[NSMutableDictionary new];previousAppSample=0;pressure=pressureName();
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
            double measured=r.connected?signal_bpm(&c,t):0;
            BOOL clockPresent=r.connected && !c.stopped && c.last>0 && t-c.last<=fmax(.25,c.period*4);
            if(measured>0)r.lastBPM=measured;
            else if(!clockPresent)r.lastBPM=0;
            double bpm=measured>0?measured:(clockPresent?r.lastBPM:0);
            SignalClockStats clockStats={0};
            bool clockOK=r.connected && signal_clock_stats(&c,t,&clockStats);
            unsigned notes[SIGNAL_ACTIVITY_BINS],controls[SIGNAL_ACTIVITY_BINS];
            int ccTrace[SIGNAL_ACTIVITY_BINS];
            signal_activity(&c,t,notes,controls);
            signal_cc_values(&c,t,ccTrace);
            NSMutableArray *noteBins=[NSMutableArray arrayWithCapacity:SIGNAL_ACTIVITY_BINS],*ccBins=[NSMutableArray arrayWithCapacity:SIGNAL_ACTIVITY_BINS],*ccValues=[NSMutableArray arrayWithCapacity:SIGNAL_ACTIVITY_BINS];
            for(unsigned i=0;i<SIGNAL_ACTIVITY_BINS;i++){[noteBins addObject:@(notes[i])];[ccBins addObject:@(controls[i])];[ccValues addObject:@(ccTrace[i])];}
            double dt=t-r.previousTime;
            double rate=r.connected&&dt>0?(c.messages-r.previousMessages)/dt:0;
            r.previousTime=t;r.previousMessages=c.messages;
            if(bpm>0&&!r.clockLive){event(@"MIDI",r.name,r.sawClock?@"Clock returned":@"Clock acquired",@"Timestamped MIDI clock",NO);r.sawClock=YES;}
            if(r.clockLive && (c.stopped || !r.connected || (c.last>0 && t-c.last>fmax(.25,c.period*4)))){
                if(r.connected)event(@"MIDI",r.name,@"Clock idle",c.stopped?@"MIDI Stop received":@"No recent timestamped clock pulses; transport may be stopped",NO);
                r.clockLive=NO;
            }else if(bpm>0)r.clockLive=YES;
            [m addObject:@{@"id":r.key,@"name":r.name,@"connected":r.connected?@YES:@NO,@"subscribed":r.subscribed?@YES:@NO,@"rate":@(rate),
                @"bpm":bpm>0?@(bpm):[NSNull null],@"jitter":clockOK?@(clockStats.average):[NSNull null],
                @"jitterP95":clockOK?@(clockStats.p95):[NSNull null],@"jitterRMS":clockOK?@(clockStats.rms):[NSNull null],
                @"jitterBias":clockOK?@(clockStats.bias):[NSNull null],@"jitterWander":clockOK?@(clockStats.wander):[NSNull null],
                @"missedClocks":clockOK?@(clockStats.missed):[NSNull null],
                @"noteBins":noteBins,@"ccBins":ccBins,@"ccValues":ccValues,@"clockSeen":r.sawClock?@YES:@NO,@"clockStopped":c.stopped?@YES:@NO,@"messages":@(c.messages),@"clocks":@(c.clocks),@"missingTimestamp":@(c.missingTimestamp),@"coincident":@(c.coincident)}];
        }
        // Keep registry instances for topology and raw events. Group removals by model and port.
        double observed=elapsed();
        for(NSMutableDictionary *r in usb.allValues)r[@"portKey"]=usbPortKey(r);
        for(NSDictionary *r in usb.allValues){
            NSMutableDictionary *entry=[r mutableCopy];
            NSInteger drops=[usbDisconnects[r[@"portKey"]] integerValue];
            entry[@"disconnects"]=@(drops);
            if(!usbStatus && observed>=60)entry[@"disconnectsPerHour"]=@(3600.0*drops/observed);
            double stop=r[@"removedAt"]?[r[@"removedAt"] doubleValue]:observed;
            if(r[@"observedSince"])entry[@"observedSeconds"]=@(fmax(0,stop-[r[@"observedSince"] doubleValue]));
            [u addObject:entry];
        }
        NSDictionary *sys=systemMetrics();
        NSMutableArray *inst=[NSMutableArray new];
        for(NSDictionary *row in instruments){
            NSMutableDictionary *entry=[row mutableCopy];
            NSDictionary *group=appGroups[row[@"name"]];
            entry[@"cpu"]=[group[@"sampled"] boolValue]?@([group[@"cpu"] doubleValue]/MAX(1.0,[sys[@"cores"] doubleValue])):[NSNull null];
            entry[@"memory"]=group?group[@"memory"]:[NSNull null];
            [inst addObject:entry];
        }
        NSInteger usbDisconnectTotal=0;
        for(NSNumber *count in usbDisconnects.allValues)usbDisconnectTotal+=count.integerValue;
        NSDictionary *snapshot=@{@"time":@(elapsed()),@"system":sys,@"audio":a,@"midi":m,@"usb":u,@"events":[events copy],
            @"audioStatus":@(audioStatus),@"midiStatus":@(midiStatus),@"usbStatus":@(usbStatus),@"usbDisconnects":@(usbDisconnectTotal),@"instruments":inst};
        NSError *serializationError=nil;
        NSData *json=[NSJSONSerialization dataWithJSONObject:snapshot options:0 error:&serializationError];
        if(!json)NSLog(@"SIGNAL snapshot serialization failed: %@",serializationError);
        if(json)result=[[NSString alloc]initWithData:json encoding:NSUTF8StringEncoding]?:@"{}";
    }});return result;
}
void SignalClearEvents(void){
    if(!worker)return;
    dispatch_sync(worker,^{
        [events removeAllObjects];
    });
}
void SignalClearRemovedUSB(void){
    if(!worker)return;
    dispatch_sync(worker,^{
        for(NSString *key in usb.allKeys){
            if(![usb[key][@"connected"] boolValue])[usb removeObjectForKey:key];
        }
    });
}
void SignalRefreshMIDI(void){
    if(!worker)return;
    dispatch_sync(worker,^{
        refreshMIDI();
        for(NSString *key in midi.allKeys){
            MidiRecord *r=midi[key];
            if(!r.connected){
                [midi removeObjectForKey:key];
                [contexts removeObject:r];
            }
        }
    });
}
void SignalSetAudioMetering(BOOL enabled){AudioMeterSetEnabled(enabled);}
NSString *SignalAudioLevels(void){return AudioMeterLevels();}
void SignalStop(void){
    if(!worker)return;
    AudioMeterStop();
    dispatch_sync(worker,^{
        running=NO;initialized=NO;
        for(AudioRecord *r in audio.allValues)unregisterAudio(r);
        if(midiPort){MIDIPortDispose(midiPort);midiPort=0;}if(midiClient){MIDIClientDispose(midiClient);midiClient=0;}
        if(pressureSource)dispatch_source_cancel(pressureSource);
        if(usbPort){IONotificationPortDestroy(usbPort);usbPort=NULL;}
        if(arrivals)IOObjectRelease(arrivals);if(removals)IOObjectRelease(removals);
    });
}

