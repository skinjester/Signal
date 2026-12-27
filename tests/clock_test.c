#include "../Sources/Clock.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
static void send(SignalClock *s,double t){unsigned char b=0xf8;signal_midi(s,&b,1,t);}
int main(void){
    SignalClock c={0};double t=10;
    for(int i=0;i<150;i++,t+=60.0/(120*24))send(&c,t);
    assert(fabs(signal_bpm(&c,t)-120)<.01);
    assert(signal_jitter_p95(&c,t)<.00001);
    assert(signal_jitter(&c,t)<.00001);
    for(int i=0;i<150;i++,t+=60.0/(150*24))send(&c,t);
    assert(fabs(signal_bpm(&c,t)-150)<.01);
    assert(signal_jitter(&c,t)<.00001);
    assert(signal_bpm(&c,t+1)==0);
    assert(c.messages==300);
    SignalClock m={0};unsigned char p[]={0x90,60,100,61,0,0xF8,0xB0,1,100,0xF0,1,2,0xF7,0xFC};
    signal_midi(&m,p,sizeof(p),20);
    assert(m.messages==6);assert(m.clocks==1);assert(m.stopped);
    SignalClock d={0};unsigned char ticks[]={0xf8,0xf8,0xf8};
    signal_midi(&d,ticks,3,10);assert(d.coincident==2);assert(d.clocks==3);
    signal_midi(&d,ticks,3,0);assert(d.missingTimestamp==3);
    SignalClock a={0},b={0};
    for(int i=0;i<100;i++){send(&a,50+i*(60.0/(90*24)));send(&b,50+i*(60.0/(140*24)));}
    assert(fabs(signal_bpm(&a,a.last)-90)<.01);
    assert(fabs(signal_bpm(&b,b.last)-140)<.01);
    // Framed note off/on and CC, running status, interspersed clock, no timestamp.
    SignalClock activity={0}, silent={0};
    unsigned char notes[]={0x90,60,100,61,0,0xF8,0x80,60,64,0xB1,7,99,8,22};
    signal_midi_at(&activity,notes,sizeof(notes),0,100.05);
    unsigned n[SIGNAL_ACTIVITY_BINS],cc[SIGNAL_ACTIVITY_BINS];
    signal_activity(&activity,100.05,n,cc);
    assert(n[SIGNAL_ACTIVITY_BINS-1]==3 && cc[SIGNAL_ACTIVITY_BINS-1]==2);
    signal_activity(&silent,100.05,n,cc);
    assert(n[SIGNAL_ACTIVITY_BINS-1]==0 && cc[SIGNAL_ACTIVITY_BINS-1]==0);
    signal_activity(&activity,110.15,n,cc);
    for(unsigned i=0;i<SIGNAL_ACTIVITY_BINS;i++)assert(n[i]==0 && cc[i]==0);
    // Known interval errors: 95 zeros and 5 large errors -> nearest-rank P95 zero.
    SignalClock stats={0};
    stats.period=0.02;stats.intervals=101;stats.n=100;stats.last=200;
    for(unsigned i=0;i<100;i++){stats.errorTimes[i]=199;stats.errors[i]=i<95?0:0.01;}
    assert(fabs(signal_jitter(&stats,200)-0.5)<1e-9);
    assert(signal_jitter_p95(&stats,200)==0);
    stats.errors[94]=0.01;
    assert(fabs(signal_jitter_p95(&stats,200)-10)<1e-9);
    stats.last=210;
    assert(signal_jitter(&stats,210)==-1 && signal_jitter_p95(&stats,210)==-1);
    puts("PASS: steady tempo, tempo change, timeout, independent sources, MIDI framing, timestamp quality, independent note/CC bins, rolling average and P95");
    return 0;
}

