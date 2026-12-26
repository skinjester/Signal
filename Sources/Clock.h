#ifndef SIGNAL_CLOCK_H
#define SIGNAL_CLOCK_H
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
typedef struct {
    double last, period, candidate, errors[96];
    unsigned n, pos, change, intervals;
    uint64_t clocks, messages, missingTimestamp, coincident;
    unsigned char status, pending, needed;
    bool sysex, stopped;
} SignalClock;
void signal_midi(SignalClock *s,const unsigned char *data,size_t length,double timestamp);
double signal_bpm(const SignalClock *s,double now);
double signal_jitter(const SignalClock *s,double now);
#endif
