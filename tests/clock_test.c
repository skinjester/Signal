#include "../Sources/Clock.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
static void send(SignalClock *s,double t){unsigned char b=0xf8;signal_midi(s,&b,1,t);}
int main(void){
    SignalClock c={0};double t=10;
    for(int i=0;i<150;i++,t+=60.0/(120*24))send(&c,t);
    assert(fabs(signal_bpm(&c,t)-120)<.01);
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
    puts("PASS: steady tempo, tempo change, timeout, independent sources, MIDI framing, timestamp quality");
    return 0;
}
