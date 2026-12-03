#pragma once
#include <stdint.h>
typedef struct {
    double cpu;
    uint64_t cached, memory_used, memory_total, memory_app, memory_wired, memory_compressed;
    uint64_t swap_used, swapout_bytes;
    int valid_cpu, valid_memory, valid_swap;
} WUMetrics;
WUMetrics wu_metrics(void);
float wu_compute(uint32_t iterations, float seed);
// Read-only SMC access; missing keys return -1.
double wu_smc_read(const char *key);
// Copy up to capacity NUL-terminated temperature keys, five bytes each.
int wu_smc_temperature_keys(char *keys, int capacity);
void wu_smc_close(void);
int wu_core_ticks(uint32_t *ticks, int capacity);
void wu_reset_cpu(void);
void *wu_rails_open(void);
void wu_rails_close(void *);
void wu_rails_sample(void *, double, double *);
void *wu_gpu_activity_open(void);
void wu_gpu_activity_close(void *);
double wu_gpu_activity_sample(void *, double);

#define WU_CPU_STATE_LIMIT 64
typedef struct {
    char channel[64];
    uint64_t active_ticks[WU_CPU_STATE_LIMIT];
    int active_count;
    double active_ratio;
} WUCPUCoreState;
void *wu_cpu_states_open(void);
void wu_cpu_states_close(void *);
int wu_cpu_states_sample(void *, double, WUCPUCoreState *, int capacity);
