#ifndef SIGNAL_CLOCK_H
#define SIGNAL_CLOCK_H
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#define SIGNAL_JITTER_CAPACITY 2048
#define SIGNAL_ACTIVITY_BINS 100
typedef struct {
    uint64_t index;
    unsigned notes, controls;
    unsigned char ccValue;
} SignalActivityBin;
typedef struct {
    double arrival, arrivalMs, expected;
    bool paired;
} SignalJitterSample;
typedef struct {
    double average, p95, rms, bias, wander;
    unsigned missed;
} SignalClockStats;
typedef struct {
    double last, period, candidate;
    unsigned change, intervals;
    uint64_t clocks, messages, missingTimestamp, coincident;
    unsigned char status, pending, needed;
    bool sysex, stopped;
    SignalActivityBin activity[SIGNAL_ACTIVITY_BINS];
    double jitterTimes[96];
    double jitterTempo, jitterLast, prevArrival, prevTempo;
    int jitterCount, jitterHead, jitterDirection;
    unsigned jitterSeq, prevSeq, sampleN, samplePos;
    bool jitterReady, havePrev;
    SignalJitterSample samples[SIGNAL_JITTER_CAPACITY];
} SignalClock;
void signal_midi(SignalClock *s,const unsigned char *data,size_t length,double timestamp);
void signal_midi_at(SignalClock *s,const unsigned char *data,size_t length,double timestamp,double arrival);
void signal_activity(const SignalClock *s,double now,unsigned notes[SIGNAL_ACTIVITY_BINS],unsigned controls[SIGNAL_ACTIVITY_BINS]);
void signal_cc_values(const SignalClock *s,double now,int values[SIGNAL_ACTIVITY_BINS]);
double signal_jitter_p95(const SignalClock *s,double now);
double signal_bpm(const SignalClock *s,double now);
double signal_jitter(const SignalClock *s,double now);
bool signal_clock_stats(const SignalClock *s,double now,SignalClockStats *stats);
#endif

