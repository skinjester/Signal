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
    for(int i=0;i<700;i++,t+=60.0/(150*24))send(&c,t);
    assert(fabs(signal_bpm(&c,t)-150)<.01);
    assert(signal_jitter(&c,t)<.00001);
    assert(signal_bpm(&c,t+1)==0);
    assert(c.messages==850);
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
    int values[SIGNAL_ACTIVITY_BINS];
    signal_cc_values(&activity,100.05,values);
    assert(values[SIGNAL_ACTIVITY_BINS-1]==22);
    signal_activity(&silent,100.05,n,cc);
    assert(n[SIGNAL_ACTIVITY_BINS-1]==0 && cc[SIGNAL_ACTIVITY_BINS-1]==0);
    signal_cc_values(&silent,100.05,values);
    assert(values[SIGNAL_ACTIVITY_BINS-1]==-1);
    signal_activity(&activity,110.15,n,cc);
    signal_cc_values(&activity,110.15,values);
    for(unsigned i=0;i<SIGNAL_ACTIVITY_BINS;i++)assert(n[i]==0 && cc[i]==0 && values[i]==-1);
    SignalClock sweep={0};
    for(int v=0;v<=127;v++){
        unsigned char msg[]={0xB0,1,(unsigned char)v};
        signal_midi_at(&sweep,msg,3,0,200.0+v*0.1);
    }
    signal_cc_values(&sweep,212.7,values);
    assert(values[SIGNAL_ACTIVITY_BINS-1]==127);
    assert(values[0]==28);
    assert(values[50]==78);
    // INSTRUMENT stability: alternating 1 ms interval error stays near 1 ms average.
    SignalClock stats={0};
    double expected=60.0/(120*24), t0=300;
    for(int i=0;i<40;i++,t0+=expected) send(&stats,t0);
    assert(signal_jitter(&stats,t0-expected)<0.00001);
    for(int i=0;i<480;i++) {
        t0 += expected + (i%2 ? 0.001 : -0.001);
        send(&stats,t0);
    }
    assert(fabs(signal_jitter(&stats,t0)-1.0)<0.15);
    assert(fabs(signal_jitter_p95(&stats,t0)-1.0)<0.15);
    SignalClockStats reading={0};
    assert(signal_clock_stats(&stats,t0,&reading));
    assert(fabs(reading.rms-1.0)<0.15);
    assert(fabs(reading.bias)<0.15);
    assert(reading.missed==0);
    assert(reading.wander>0.5 && reading.wander<3.0);
    assert(signal_jitter(&stats,t0+1)==-1 && signal_jitter_p95(&stats,t0+1)==-1);
    SignalClock late={0};
    double lateT=400;
    for(int i=0;i<120;i++,lateT+=expected) send(&late,lateT);
    int lateReady=0;
    for(int i=1;i<=80;i++) {
        lateT += expected + i*0.00001;
        send(&late,lateT);
        if(signal_clock_stats(&late,lateT,&reading) && reading.bias>0.08) lateReady=1;
    }
    assert(lateReady);
    assert(reading.missed==0);
    SignalClock gap={0};
    double gapT=500;
    for(int i=0;i<80;i++,gapT+=expected) send(&gap,gapT);
    gapT += expected;
    send(&gap,gapT);
    for(int i=0;i<80;i++,gapT+=expected) send(&gap,gapT);
    assert(signal_clock_stats(&gap,gapT,&reading));
    assert(reading.missed==1);
    assert(reading.wander>expected*500);
    // A few percent of 4 ms misses should lift P95 while the average stays low.
    SignalClock peak={0};
    double peakT=600;
    for(int i=0;i<80;i++,peakT+=expected) send(&peak,peakT);
    for(int i=0;i<480;i++) {
        double step=expected;
        if(i%25==0) step+=0.004;
        else if(i%25==1) step-=0.004;
        peakT += step;
        send(&peak,peakT);
    }
    assert(signal_clock_stats(&peak,peakT,&reading));
    assert(reading.average<1.0);
    assert(reading.p95>2.5);
    puts("PASS: steady tempo, tempo change, timeout, independent sources, MIDI framing, timestamp quality, independent note/CC bins, rolling average and P95, RMS, bias, missed clocks");
    return 0;
}

