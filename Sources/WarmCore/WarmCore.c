#include "WarmCore.h"
#include <mach/mach.h>
#include <sys/sysctl.h>
#include <IOKit/IOKitLib.h>
#include <string.h>
#include <math.h>

static uint64_t previous_total, previous_idle;
void wu_reset_cpu(void) { previous_total = previous_idle = 0; }
WUMetrics wu_metrics(void) {
    WUMetrics m = {0};

    host_cpu_load_info_data_t cpu;
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    mach_port_t host = mach_host_self();
    if (host_statistics(host, HOST_CPU_LOAD_INFO, (host_info_t)&cpu, &count) == KERN_SUCCESS) {
        uint64_t total = 0;
        for (int i=0; i<CPU_STATE_MAX; i++) total += cpu.cpu_ticks[i];
        uint64_t idle = cpu.cpu_ticks[CPU_STATE_IDLE];
        if (previous_total && total > previous_total && idle >= previous_idle) {
            m.cpu = fmax(0, fmin(1, 1.0 - (double)(idle-previous_idle)/(total-previous_total)));
            m.valid_cpu = 1;
        }
        previous_total = total; previous_idle = idle;
    }
    size_t size = sizeof(m.memory_total);
    sysctlbyname("hw.memsize", &m.memory_total, &size, NULL, 0);
    vm_statistics64_data_t vm;
    count = HOST_VM_INFO64_COUNT;
    if (host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &count) == KERN_SUCCESS) {
        uint64_t page = (uint64_t)vm_page_size;
        // Anonymous pages include inactive app pages. Keep file-backed pages separate.
        uint64_t anonymous = vm.internal_page_count;
        uint64_t app_pages = anonymous > vm.purgeable_count ? anonymous - vm.purgeable_count : 0;
        m.memory_app = app_pages * page;
        m.memory_wired = (uint64_t)vm.wire_count * page;
        m.memory_compressed = (uint64_t)vm.compressor_page_count * page;
        m.memory_used = m.memory_app + m.memory_wired + m.memory_compressed;
        if (m.memory_total && m.memory_used > m.memory_total) m.memory_used = m.memory_total;
        m.cached = (uint64_t)vm.external_page_count * page;
        m.swapout_bytes = vm.swapouts * page;
        m.valid_memory = 1;
    }
    struct xsw_usage swap;
    size = sizeof(swap);
    if (sysctlbyname("vm.swapusage", &swap, &size, NULL, 0) == 0) {
        m.swap_used = swap.xsu_used; m.valid_swap = 1;
    }
    mach_port_deallocate(mach_task_self(), host);
    return m;
}

typedef float float4 __attribute__((ext_vector_type(4)));
__attribute__((noinline)) float wu_compute(uint32_t iterations, float seed) {
    float4 a = {seed, .2f, .3f, .4f}, b = {.5f,.6f,.7f,.8f};
    float4 c = {.9f,.8f,.7f,.6f}, d = {.1f,.3f,.5f,.7f};
    float4 e = a + .1f, f = b + .2f, g = c + .3f, h = d + .4f;
    for (uint32_t i=0; i<iterations; i++) {
        a = a * .99991f + .000031f;
        b = b * .99989f + .000041f;
        c = c * .99987f + .000051f;
        d = d * .99983f + .000061f;
        e = e * .99979f + .000071f;
        f = f * .99977f + .000081f;
        g = g * .99973f + .000091f;
        h = h * .99971f + .000101f;
    }
    float4 sum = a+b+c+d+e+f+g+h;
    return sum[0]+sum[1]+sum[2]+sum[3];
}

// AppleSMC user-client ABI. Only selector 2 read commands 9 / 5 / 8 are sent.
typedef struct { uint8_t major, minor, build, reserved; uint16_t release; } SMCVersion;
typedef struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } SMCLimit;
typedef struct { uint32_t dataSize, dataType; uint8_t dataAttributes; } SMCKeyInfo;
typedef struct {
    uint32_t key; SMCVersion vers; SMCLimit pLimitData; SMCKeyInfo keyInfo;
    uint8_t result, status, data8; uint32_t data32; uint8_t bytes[32];
} SMCParam;
static io_connect_t smc = IO_OBJECT_NULL;
static int attempted = 0;
static uint32_t code(const char *s) { return ((uint32_t)s[0]<<24)|((uint32_t)s[1]<<16)|((uint32_t)s[2]<<8)|(uint8_t)s[3]; }
static int call(SMCParam *in, SMCParam *out) {
    size_t n = sizeof(*out);
    return IOConnectCallStructMethod(smc, 2, in, sizeof(*in), out, &n) == KERN_SUCCESS && out->result == 0;
}
double wu_smc_read(const char *key) {
    if (!attempted) {
        attempted = 1;
        io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
        if (service) { IOServiceOpen(service, mach_task_self(), 0, &smc); IOObjectRelease(service); }
    }
    if (!smc || !key || strlen(key)!=4) return -1;
    SMCParam in = {0}, out = {0};
    in.key = code(key); in.data8 = 9;
    if (!call(&in, &out) || out.keyInfo.dataSize > 32 || !out.keyInfo.dataSize) return -1;
    in.keyInfo = out.keyInfo; in.data8 = 5;
    if (!call(&in, &out)) return -1;
    uint8_t *b = out.bytes;
    if (in.keyInfo.dataType == code("flt ") && in.keyInfo.dataSize == 4) {
        float f; memcpy(&f,b,4); return isfinite(f) ? f : -1;
    }
    if (in.keyInfo.dataType == code("sp78") && in.keyInfo.dataSize == 2)
        return (int16_t)((b[0]<<8)|b[1])/256.0;
    if (in.keyInfo.dataType == code("fpe2") && in.keyInfo.dataSize == 2) return ((b[0]<<8)|b[1])/4.0;
    if (in.keyInfo.dataType == code("ui8 ") && in.keyInfo.dataSize == 1) return b[0];
    if (in.keyInfo.dataType == code("ui16") && in.keyInfo.dataSize == 2) return (b[0]<<8)|b[1];
    if (in.keyInfo.dataType == code("ui32") && in.keyInfo.dataSize == 4)
        return ((uint32_t)b[0]<<24)|((uint32_t)b[1]<<16)|((uint32_t)b[2]<<8)|b[3];
    return -1;
}
int wu_smc_temperature_keys(char *keys, int capacity) {
    double count = wu_smc_read("#KEY");
    if (!keys || capacity <= 0 || count < 1 || count > 16384) return 0;
    int written = 0;
    for (uint32_t index = 0; index < (uint32_t)count && written < capacity; index++) {
        SMCParam in = {.data8 = 8, .data32 = index}, out = {0};
        if (!call(&in, &out) || out.key >> 24 != 'T') continue;
        char group = (char)(out.key >> 16);
        if (group != 'p' && group != 'e' && group != 'g') continue;
        char *key = keys + written++ * 5;
        key[0] = 'T'; key[1] = group; key[2] = (char)(out.key >> 8);
        key[3] = (char)out.key; key[4] = '\0';
    }
    return written;
}
void wu_smc_close(void) { if (smc) IOServiceClose(smc); smc = 0; attempted = 0; }

int wu_core_ticks(uint32_t *ticks, int capacity) {
    natural_t cores = 0;
    processor_info_array_t info = NULL;
    mach_msg_type_number_t count = 0;
    mach_port_t host = mach_host_self();
    kern_return_t result = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &info, &count);
    mach_port_deallocate(mach_task_self(), host);
    if (result != KERN_SUCCESS) return 0;
    int valid = count == cores * CPU_STATE_MAX && count <= capacity;
    if (valid) memcpy(ticks, info, count * sizeof(*ticks));
    vm_deallocate(mach_task_self(), (vm_address_t)info, count * sizeof(*info));
    return valid ? (int)cores : 0;
}
