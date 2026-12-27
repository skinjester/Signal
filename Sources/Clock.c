#include "Clock.h"
#include <math.h>
#include <stdlib.h>
#include <limits.h>
static void reset_intervals(SignalClock *s) {
    s->period=0; s->n=0; s->pos=0; s->change=0; s->intervals=0;
}
static void tick(SignalClock *s,double t) {
    s->clocks++; s->stopped=false;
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
        // Preserve isolated timing deviations in jitter; discard them after tempo reacquisition.
    }else{s->change=0;}
    s->errors[s->pos]=e;s->errorTimes[s->pos]=t;
    s->pos=(s->pos+1)%SIGNAL_JITTER_CAPACITY;if(s->n<SIGNAL_JITTER_CAPACITY)s->n++;
    if(!s->change && fabs(e)<=s->period*0.15)s->period+=0.025*e;
    s->intervals++;
}
static unsigned data_count(unsigned char b) {
    if(b<0xF0)return ((b&0xF0)==0xC0||(b&0xF0)==0xD0)?1:2;
    switch(b){case 0xF1:case 0xF3:return 1;case 0xF2:return 2;default:return 0;}
}
static void activity(SignalClock *s,unsigned char status,double arrival) {
    if(!isfinite(arrival)||arrival<=0)return;
    unsigned type=status&0xF0;
    if(type!=0x80&&type!=0x90&&type!=0xB0)return;
    uint64_t index=(uint64_t)floor(arrival*10);
    SignalActivityBin *bin=&s->activity[index%SIGNAL_ACTIVITY_BINS];
    if(bin->index!=index){*bin=(SignalActivityBin){.index=index};}
    unsigned *count=type==0xB0?&bin->controls:&bin->notes;
    if(*count<UINT_MAX)(*count)++;
}
void signal_midi_at(SignalClock *s,const unsigned char *d,size_t length,double ts,double arrival) {
    for(size_t i=0;i<length;i++){
        unsigned char b=d[i];
        if(b>=0xF8){
            s->messages++;
            if(b==0xF8)tick(s,ts);
            if(b==0xFC){s->stopped=true;s->last=0;reset_intervals(s);}
            if(b==0xFA||b==0xFB){s->stopped=false;s->last=0;reset_intervals(s);}
            continue;
        }
        if(b==0xF0){s->sysex=true;s->status=0;s->pending=0;continue;}
        if(b==0xF7){if(s->sysex)s->messages++;s->sysex=false;s->status=0;s->pending=0;continue;}
        if(b&0x80){s->sysex=false;s->status=b;s->needed=data_count(b);s->pending=0;
            if(!s->needed){s->messages++;s->status=0;}continue;}
        if(s->sysex||!s->status)continue;
        if(++s->pending==s->needed){s->messages++;activity(s,s->status,arrival);s->pending=0;if(s->status>=0xF0)s->status=0;}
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
double signal_bpm(const SignalClock *s,double now) {
    if(s->stopped||s->intervals<6||s->period<=0||s->change>=2||now-s->last>fmax(0.25,s->period*4))return 0;
    return 60.0/(24.0*s->period);
}
static unsigned recent_errors(const SignalClock *s,double now,double *values,double *sum) {
    unsigned n=0;*sum=0;
    for(unsigned i=0;i<s->n;i++){
        if(s->errorTimes[i]<now-10 || s->errorTimes[i]>now)continue;
        double error=fabs(s->errors[i])*1000;
        if(values)values[n]=error;
        *sum+=error;n++;
    }
    return n;
}
double signal_jitter(const SignalClock *s,double now) {
    if(!signal_bpm(s,now))return -1;
    double sum;unsigned n=recent_errors(s,now,NULL,&sum);
    return n>=6?sum/n:-1;
}
static int compare_error(const void *a,const void *b) {
    double x=*(const double *)a,y=*(const double *)b;
    return (x>y)-(x<y);
}
double signal_jitter_p95(const SignalClock *s,double now) {
    if(!signal_bpm(s,now))return -1;
    double values[SIGNAL_JITTER_CAPACITY],sum;
    unsigned n=recent_errors(s,now,values,&sum);
    if(n<6)return -1;
    qsort(values,n,sizeof(double),compare_error);
    return values[(unsigned)ceil(n*.95)-1];
}
