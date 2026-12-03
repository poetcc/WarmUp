// Optional, read-only Energy Model subscription. Drop unknown names and units.
#include <CoreFoundation/CoreFoundation.h>
#include "WarmCore.h"
#include <stdio.h>
#include <string.h>
#include <math.h>
#define OPTIONAL __attribute__((weak_import))
extern CFMutableDictionaryRef IOReportCopyChannelsInGroup(CFStringRef,CFStringRef,uint64_t,uint64_t,uint64_t) OPTIONAL;
extern CFTypeRef IOReportCreateSubscription(void*,CFMutableDictionaryRef,CFMutableDictionaryRef*,uint64_t,CFTypeRef) OPTIONAL;
extern CFDictionaryRef IOReportCreateSamples(CFTypeRef,CFMutableDictionaryRef,CFTypeRef) OPTIONAL;
extern CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef,CFDictionaryRef,CFTypeRef) OPTIONAL;
extern CFStringRef IOReportChannelGetChannelName(CFDictionaryRef) OPTIONAL;
extern CFStringRef IOReportChannelGetUnitLabel(CFDictionaryRef) OPTIONAL;
extern int64_t IOReportSimpleGetIntegerValue(CFDictionaryRef,int) OPTIONAL;
extern int32_t IOReportStateGetCount(CFDictionaryRef) OPTIONAL;
extern CFStringRef IOReportStateGetNameForIndex(CFDictionaryRef,int32_t) OPTIONAL;
extern int64_t IOReportStateGetResidency(CFDictionaryRef,int32_t) OPTIONAL;
typedef struct { CFMutableDictionaryRef channels; CFTypeRef sub; CFDictionaryRef prev; double time; } Report;

static Report *report_open(CFStringRef group, CFStringRef subgroup) {
    if (!IOReportCopyChannelsInGroup || !IOReportCreateSubscription || !IOReportCreateSamples ||
        !IOReportCreateSamplesDelta || !IOReportChannelGetChannelName) return NULL;
    CFMutableDictionaryRef list = IOReportCopyChannelsInGroup(group,subgroup,0,0,0);
    if (!list) return NULL;
    Report *r = calloc(1,sizeof(*r)); if (!r) { CFRelease(list); return NULL; }
    r->sub = IOReportCreateSubscription(NULL,list,&r->channels,0,NULL); CFRelease(list);
    if (r->sub && r->channels) return r;
    if (r->sub) CFRelease(r->sub);
    if (r->channels) CFRelease(r->channels);
    free(r); return NULL;
}
static void report_close(Report *r) {
    if (!r) return;
    if (r->prev) CFRelease(r->prev);
    CFRelease(r->sub); CFRelease(r->channels); free(r);
}
static CFDictionaryRef report_delta(Report *r, double time, double *dt) {
    if (!r) return NULL;
    CFDictionaryRef now = IOReportCreateSamples(r->sub,r->channels,NULL);
    if (!now) return NULL;
    *dt = time-r->time;
    CFDictionaryRef delta = r->prev && *dt > 0.1 && *dt < 12 ? IOReportCreateSamplesDelta(r->prev,now,NULL) : NULL;
    if (r->prev) CFRelease(r->prev);
    r->prev = now; r->time = time;
    return delta;
}
void *wu_rails_open(void) {
    if (!IOReportChannelGetUnitLabel || !IOReportSimpleGetIntegerValue) return NULL;
    return report_open(CFSTR("Energy Model"), NULL);
}
void wu_rails_close(void *handle) { report_close(handle); }
void wu_rails_sample(void *handle, double time, double *out) {
    double dt;
    CFDictionaryRef delta = report_delta(handle,time,&dt);
    if (!delta) return;
    CFArrayRef array = CFDictionaryGetValue(delta,CFSTR("IOReportChannels"));
    if (array && CFGetTypeID(array)==CFArrayGetTypeID()) for (CFIndex i=0;i<CFArrayGetCount(array);i++) {
        CFDictionaryRef ch=CFArrayGetValueAtIndex(array,i);
        CFStringRef name=IOReportChannelGetChannelName(ch), unit=IOReportChannelGetUnitLabel(ch);
        if (!name || !unit) continue;
        int j = CFEqual(name,CFSTR("CPU Energy")) ? 0 : CFEqual(name,CFSTR("GPU Energy")) ? 1 : (CFEqual(name,CFSTR("DRAM Energy")) || CFEqual(name,CFSTR("DRAM"))) ? 2 : CFEqual(name,CFSTR("DISP")) ? 3 : CFEqual(name,CFSTR("ANE")) ? 4 : -1;
        if (j<0) continue;
        double scale = CFEqual(unit,CFSTR("mJ")) ? 1e-3 : CFEqual(unit,CFSTR("uJ")) ? 1e-6 : CFEqual(unit,CFSTR("nJ")) ? 1e-9 : CFEqual(unit,CFSTR("J")) ? 1 : 0;
        double w=IOReportSimpleGetIntegerValue(ch,0)*scale/dt;
        if (scale && w > 0 && w <= 400 && out[j]<0) out[j]=w;
    }
    CFRelease(delta);
}

void *wu_gpu_activity_open(void) {
    if (!IOReportStateGetCount || !IOReportStateGetNameForIndex || !IOReportStateGetResidency) return NULL;
    return report_open(CFSTR("GPU Stats"), CFSTR("GPU Performance States"));
}
void wu_gpu_activity_close(void *handle) { report_close(handle); }

static double gpu_active_fraction(CFDictionaryRef channel) {
    int32_t count = IOReportStateGetCount(channel);
    if (count < 2 || count > 128) return -1;
    double total = 0, idle = 0;
    int has_idle = 0;
    for (int32_t index = 0; index < count; index++) {
        CFStringRef name = IOReportStateGetNameForIndex(channel, index);
        int64_t residency = IOReportStateGetResidency(channel, index);
        if (!name || !CFStringGetLength(name) || residency < 0) return -1;
        total += (double)residency;
        if (CFEqual(name, CFSTR("IDLE")) || CFEqual(name, CFSTR("OFF")) || CFEqual(name, CFSTR("DOWN"))) {
            idle += (double)residency;
            has_idle = 1;
        }
    }
    return has_idle && total > 0 ? (total - idle) / total : -1;
}

double wu_gpu_activity_sample(void *handle, double time) {
    double dt;
    CFDictionaryRef delta = report_delta(handle, time, &dt);
    if (!delta) return -1;
    double result = -1;
    CFArrayRef channels = CFDictionaryGetValue(delta, CFSTR("IOReportChannels"));
    if (channels && CFGetTypeID(channels) == CFArrayGetTypeID()) {
        for (CFIndex index = 0; index < CFArrayGetCount(channels); index++) {
            CFDictionaryRef channel = CFArrayGetValueAtIndex(channels, index);
            CFStringRef name = IOReportChannelGetChannelName(channel);
            if (name && CFEqual(name, CFSTR("GPUPH"))) {
                result = gpu_active_fraction(channel);
                break;
            }
        }
    }
    CFRelease(delta);
    return result;
}

void *wu_cpu_states_open(void) {
    if (!IOReportStateGetCount || !IOReportStateGetNameForIndex || !IOReportStateGetResidency) return NULL;
    return report_open(CFSTR("CPU Stats"), CFSTR("CPU Core Performance States"));
}

void wu_cpu_states_close(void *handle) { report_close(handle); }

static void read_core_states(CFDictionaryRef channel, WUCPUCoreState *core) {
    int32_t count = IOReportStateGetCount(channel);
    double idle = 0, active = 0;
    int idle_states = 0, active_states = 0;
    int can_map_frequency = 1;
    core->active_ratio = -1;
    core->active_count = 0;
    if (count < 2 || count > WU_CPU_STATE_LIMIT) return;

    for (int32_t i = 0; i < count; i++) {
        CFStringRef name = IOReportStateGetNameForIndex(channel, i);
        int64_t ticks = IOReportStateGetResidency(channel, i);
        if (!name || !CFStringGetLength(name) || ticks < 0) return;
        if (CFEqual(name, CFSTR("IDLE")) || CFEqual(name, CFSTR("DOWN")) || CFEqual(name, CFSTR("OFF"))) {
            idle += (double)ticks;
            idle_states++;
        } else {
            UniChar first = CFStringGetCharacterAtIndex(name, 0);
            if (first != 'V' && first != 'P') return;
            if (first == 'V') {
                char state[32];
                int voltage_index = -1, performance_index = -1, consumed = 0;
                if (!CFStringGetCString(name, state, sizeof(state), kCFStringEncodingUTF8) ||
                    sscanf(state, "V%dP%d%n", &voltage_index, &performance_index, &consumed) != 2 ||
                    state[consumed] != '\0' || voltage_index != active_states || performance_index < 0) {
                    can_map_frequency = 0;
                }
            } else {
                can_map_frequency = 0;
            }
            core->active_ticks[active_states++] = (uint64_t)ticks;
            active += (double)ticks;
        }
    }
    if (idle_states && active_states && active + idle > 0) {
        core->active_ratio = active / (active + idle);
        if (can_map_frequency) core->active_count = active_states;
    }
}

int wu_cpu_states_sample(void *handle, double time, WUCPUCoreState *out, int capacity) {
    double dt;
    CFDictionaryRef delta = report_delta(handle, time, &dt);
    if (!delta) return 0;
    int count = 0;
    CFArrayRef channels = CFDictionaryGetValue(delta, CFSTR("IOReportChannels"));
    if (channels && CFGetTypeID(channels) == CFArrayGetTypeID() && CFArrayGetCount(channels) <= capacity) {
        for (CFIndex i = 0; i < CFArrayGetCount(channels); i++) {
            CFDictionaryRef channel = CFArrayGetValueAtIndex(channels, i);
            CFStringRef name = IOReportChannelGetChannelName(channel);
            if (name && CFStringGetCString(name, out[count].channel, sizeof(out[count].channel), kCFStringEncodingUTF8)) {
                read_core_states(channel, &out[count]);
                count++;
            }
        }
    }
    CFRelease(delta);
    return count;
}
