#include "Clock.h"
#include <math.h>
#include <stdlib.h>
#include <limits.h>
static void reset_intervals(SignalClock *s) {
    s->period=0; s->change=0; s->intervals=0;
}
static void reset_jitter(SignalClock *s) {
    s->jitterTempo=120; s->jitterLast=-1; s->prevArrival=0; s->prevTempo=0;
    s->jitterCount=0; s->jitterHead=0; s->jitterDirection=0;
    s->jitterSeq=0; s->prevSeq=0; s->sampleN=0; s->samplePos=0;
    s->jitterReady=true; s->havePrev=false;
}
static double lock_fit(const SignalClock *s,int n) {
    double sum=0, mid=(n-1)*0.5;
    for(int i=0;i<n;i++)
        sum+=(mid-i)*(s->jitterTimes[(s->jitterHead+95-i)%96]-s->jitterLast);
    return sum>0 ? 2.5*n*(n*n-1)/(12.0*sum) : s->jitterTempo;
}
static void tempo_lock(SignalClock *s,double t) {
    if(s->jitterLast<0 || t-s->jitterLast>0.35) s->jitterCount=s->jitterDirection=0;
    s->jitterLast=t;
    s->jitterTimes[s->jitterHead]=t;
    s->jitterHead=(s->jitterHead+1)%96;
    if(s->jitterCount<96) s->jitterCount++;
    if(s->jitterCount<5) return;
    double fast=lock_fit(s,s->jitterCount<12?s->jitterCount:12);
    if(fast<10) fast=10;
    if(fast>500) fast=500;
    double slow=lock_fit(s,s->jitterCount);
    double delta=fast-s->jitterTempo;
    double gate=fmax(0.45,fast*fast*0.000065);
    int sign=delta>gate?1:delta<-gate?-1:0;
    s->jitterDirection=sign==0?0:s->jitterDirection*sign>0?s->jitterDirection+sign:sign;
    if(s->jitterCount==5 || abs(s->jitterDirection)>=3) {
        s->jitterTempo=round(fast*10)/10;
        s->jitterDirection=0;
        if(s->jitterCount>12) s->jitterCount=12;
    } else if(s->jitterCount>=32 && fabs(slow-s->jitterTempo)>fmax(0.075,slow*slow*0.000008*pow(48.0/s->jitterCount,1.5))) {
        s->jitterTempo=round(slow*10)/10;
    }
}
static void jitter_tick(SignalClock *s,double arrival) {
    if(!s->jitterReady) reset_jitter(s);
    if(!isfinite(arrival) || arrival<=0) return;
    double reference=s->jitterCount>=5?s->jitterTempo:0;
    tempo_lock(s,arrival);
    s->jitterSeq++;
    SignalJitterSample row={.arrival=arrival,.arrivalMs=-1,.expected=-1,.paired=false};
    if(s->havePrev && s->jitterSeq==s->prevSeq+1) {
        row.arrivalMs=1000*(arrival-s->prevArrival);
        if(reference>0) row.expected=2500.0/reference;
        row.paired=row.expected>0 && row.arrivalMs>=0 && row.arrivalMs<=350;
    }
    s->samples[s->samplePos]=row;
    s->samplePos=(s->samplePos+1)%SIGNAL_JITTER_CAPACITY;
    if(s->sampleN<SIGNAL_JITTER_CAPACITY) s->sampleN++;
    s->prevArrival=arrival; s->prevTempo=reference; s->prevSeq=s->jitterSeq; s->havePrev=true;
}
static void tick(SignalClock *s,double t,double arrival) {
    s->clocks++; s->stopped=false;
    jitter_tick(s,arrival>0?arrival:t);
    if(t<=0){s->missingTimestamp++;return;}
    if(s->last>0 && t<=s->last){s->coincident++;return;}
    double dt=t-s->last;
    if(s->last<=0 || dt>0.5){reset_intervals(s);s->last=t;return;}
    s->last=t;
    if(dt<0.002 || dt>0.25)return;
    if(s->period<=0){s->period=dt;s->intervals=1;return;}
    double e=dt-s->period;
    if(fabs(e)>s->period*0.15){
        if(!s->change || fabs(dt-s->candidate)>s->candidate*0.08){
            s->candidate=dt;s->change=1;
        }else if(++s->change>=3){
            reset_intervals(s);s->period=dt;s->intervals=1;return;
        }
    }else{s->change=0;}
    if(!s->change && fabs(e)<=s->period*0.15)s->period+=0.025*e;
    s->intervals++;
}
static unsigned data_count(unsigned char b) {
    if(b<0xF0)return ((b&0xF0)==0xC0||(b&0xF0)==0xD0)?1:2;
    switch(b){case 0xF1:case 0xF3:return 1;case 0xF2:return 2;default:return 0;}
}
static void activity(SignalClock *s,unsigned char status,double arrival,unsigned char value) {
    if(!isfinite(arrival)||arrival<=0)return;
    unsigned type=status&0xF0;
    if(type!=0x80&&type!=0x90&&type!=0xB0)return;
    uint64_t index=(uint64_t)floor(arrival*10);
    SignalActivityBin *bin=&s->activity[index%SIGNAL_ACTIVITY_BINS];
    if(bin->index!=index){*bin=(SignalActivityBin){.index=index};}
    unsigned *count=type==0xB0?&bin->controls:&bin->notes;
    if(*count<UINT_MAX)(*count)++;
    if(type==0xB0)bin->ccValue=value&0x7F;
}
void signal_midi_at(SignalClock *s,const unsigned char *d,size_t length,double ts,double arrival) {
    for(size_t i=0;i<length;i++){
        unsigned char b=d[i];
        if(b>=0xF8){
            s->messages++;
            if(b==0xF8)tick(s,ts,arrival);
            if(b==0xFC){s->stopped=true;s->last=0;reset_intervals(s);reset_jitter(s);}
            if(b==0xFA||b==0xFB){s->stopped=false;s->last=0;reset_intervals(s);reset_jitter(s);}
            continue;
        }
        if(b==0xF0){s->sysex=true;s->status=0;s->pending=0;continue;}
        if(b==0xF7){if(s->sysex)s->messages++;s->sysex=false;s->status=0;s->pending=0;continue;}
        if(b&0x80){s->sysex=false;s->status=b;s->needed=data_count(b);s->pending=0;
            if(!s->needed){s->messages++;s->status=0;}continue;}
        if(s->sysex||!s->status)continue;
        if(++s->pending==s->needed){s->messages++;activity(s,s->status,arrival,b);s->pending=0;if(s->status>=0xF0)s->status=0;}
    }
}
void signal_midi(SignalClock *s,const unsigned char *d,size_t length,double ts) {
    signal_midi_at(s,d,length,ts,ts);
}
void signal_activity(const SignalClock *s,double now,unsigned notes[SIGNAL_ACTIVITY_BINS],unsigned controls[SIGNAL_ACTIVITY_BINS]) {
    uint64_t last=now>0?(uint64_t)floor(now*10):0;
    for(unsigned i=0;i<SIGNAL_ACTIVITY_BINS;i++){
        notes[i]=controls[i]=0;
        unsigned age=SIGNAL_ACTIVITY_BINS-1-i;
        if(last<age)continue;
        uint64_t index=last-age;
        const SignalActivityBin *b=&s->activity[index%SIGNAL_ACTIVITY_BINS];
        if(b->index==index){notes[i]=b->notes;controls[i]=b->controls;}
    }
}
void signal_cc_values(const SignalClock *s,double now,int values[SIGNAL_ACTIVITY_BINS]) {
    uint64_t last=now>0?(uint64_t)floor(now*10):0;
    for(unsigned i=0;i<SIGNAL_ACTIVITY_BINS;i++){
        values[i]=-1;
        unsigned age=SIGNAL_ACTIVITY_BINS-1-i;
        if(last<age)continue;
        uint64_t index=last-age;
        const SignalActivityBin *b=&s->activity[index%SIGNAL_ACTIVITY_BINS];
        if(b->index==index && b->controls)values[i]=b->ccValue;
    }
}
double signal_bpm(const SignalClock *s,double now) {
    if(s->stopped||s->intervals<6||s->period<=0||s->change>=2||now-s->last>fmax(0.25,s->period*4))return 0;
    return 60.0/(24.0*s->period);
}
static int compare_error(const void *a,const void *b) {
    double x=*(const double *)a,y=*(const double *)b;
    return (x>y)-(x<y);
}
bool signal_clock_stats(const SignalClock *s,double now,SignalClockStats *stats) {
    if(!stats) return false;
    *stats=(SignalClockStats){0};
    if(s->stopped || !s->jitterReady || !s->sampleN || s->jitterLast<0) return false;
    const SignalJitterSample *last=&s->samples[(s->samplePos+SIGNAL_JITTER_CAPACITY-1)%SIGNAL_JITTER_CAPACITY];
    if(now-last->arrival>fmax(0.35,last->expected*0.004)) return false;
    double errors[SIGNAL_JITTER_CAPACITY], signedErrors[SIGNAL_JITTER_CAPACITY];
    unsigned n=0, missed=0;
    double sum=0, signedSum=0, squares=0;
    for(unsigned i=0;i<s->sampleN;i++) {
        const SignalJitterSample *row=&s->samples[(s->samplePos+SIGNAL_JITTER_CAPACITY-1-i)%SIGNAL_JITTER_CAPACITY];
        if(row->arrival<=now-10) break;
        if(row->expected>0 && last->expected>0 && fabs(row->expected-last->expected)>0.05*last->expected) break;
        if(row->expected>0 && row->arrivalMs>=1.5*row->expected) {
            int periods=(int)llround(row->arrivalMs/row->expected);
            if(periods>=2) missed+=(unsigned)(periods-1);
        }
        if(row->arrivalMs>350) break;
        if(!row->paired) continue;
        double signedError=row->arrivalMs-row->expected;
        double error=fabs(signedError);
        errors[n]=error;
        signedErrors[n++]=signedError;
        sum+=error;
        signedSum+=signedError;
        squares+=signedError*signedError;
    }
    if(n<24) return false;
    stats->average=sum/n;
    stats->bias=signedSum/n;
    stats->rms=sqrt(squares/n);
    stats->missed=missed;
    double phase=0, low=0, high=0;
    for(unsigned i=n;i>0;i--) {
        phase+=signedErrors[i-1];
        if(phase<low) low=phase;
        if(phase>high) high=phase;
    }
    stats->wander=high-low;
    qsort(errors,n,sizeof(double),compare_error);
    stats->p95=errors[(n*95-1)/100];
    return true;
}
double signal_jitter(const SignalClock *s,double now) {
    SignalClockStats stats;
    return signal_clock_stats(s,now,&stats)?stats.average:-1;
}
double signal_jitter_p95(const SignalClock *s,double now) {
    SignalClockStats stats;
    return signal_clock_stats(s,now,&stats)?stats.p95:-1;
}
