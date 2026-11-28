#include "PulseDeckSensors.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <sys/sysctl.h>
#include <dlfcn.h>
#include <ctype.h>
#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

// Independently implemented from the supplied ABI, no third-party source copied.
// IOReport is private and optional: every symbol is verified before use.
typedef struct IOReportSubscription *IOReportSubscriptionRef;
typedef struct {
    CFMutableDictionaryRef (*copyChannels)(CFStringRef, CFStringRef, uint64_t, uint64_t, uint64_t);
    IOReportSubscriptionRef (*subscribe)(void *, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef);
    CFDictionaryRef (*samples)(IOReportSubscriptionRef, CFMutableDictionaryRef, CFTypeRef);
    CFDictionaryRef (*delta)(CFDictionaryRef, CFDictionaryRef, CFTypeRef);
    CFStringRef (*group)(CFDictionaryRef);
    CFStringRef (*subgroup)(CFDictionaryRef);
    CFStringRef (*channel)(CFDictionaryRef);
    CFStringRef (*stateName)(CFDictionaryRef, int32_t);
    int32_t (*stateCount)(CFDictionaryRef);
    int64_t (*residency)(CFDictionaryRef, int32_t);
} ReportAPI;

extern void *fm_smc_open(void);
extern void fm_smc_sample(void *, FMReading *, FMReading *);
extern void fm_smc_close(void *);

struct FMSensors {
    void *library, *smc;
    ReportAPI api;
    IOReportSubscriptionRef subscription;
    CFMutableDictionaryRef subscribed;
    CFDictionaryRef previous;
    FMStatus reportStatus;
    int32_t reportError;
    char chip[128];
    double nextReportRetry, nextSMCRetry;
};

static FMReading missing(FMStatus status, int32_t error) {
    FMReading result = {0};
    result.status = status;
    result.error = error;
    return result;
}

static bool inactive(const char *name, FMDevice device) {
    if (!name) return false;
    return device == FM_DEVICE_GPU ? !strcmp(name, "OFF") : (!strcmp(name, "IDLE") || !strcmp(name, "DOWN"));
}

static double explicit_mhz(const char *label) {
    if (!label || !isdigit((unsigned char)*label)) return NAN;
    char *end;
    errno = 0;
    double number = strtod(label, &end);
    if (errno || !isfinite(number) || number <= 0) return NAN;
    while (*end == ' ') end++;
    if (!strcmp(end, "Hz")) number /= 1000000;
    else if (strcmp(end, "MHz")) return NAN;
    return number > 0 && number <= 20000 ? number : NAN;
}

void fm_parse_states(const FMState *states, size_t count, FMDevice device,
                     const double *table, size_t frequencies, FMReading *usage, FMReading *frequency) {
    *usage = missing(FM_UNAVAILABLE, 0);
    *frequency = missing(FM_UNSUPPORTED, 0);
    if (!states || count == 0 || count > 256 || device == FM_DEVICE_UNKNOWN) return;
    // A table's shape alone never proves a channel-to-frequency association.
    // Only observed, explicit Hz/MHz state labels are currently supported.
    (void)table;
    (void)frequencies;
    long double total = 0, active = 0, weighted = 0;
    bool knownFrequency = true;
    for (size_t i = 0; i < count; i++) {
        if (!states[i].name || states[i].residency < 0) return;
        long double residency = states[i].residency;
        total += residency;
        if (inactive(states[i].name, device)) continue;
        active += residency;
        double mhz = explicit_mhz(states[i].name);
        if (!isfinite(mhz) || mhz <= 0 || mhz > 20000) knownFrequency = false;
        else weighted += residency * mhz;
    }
    if (total <= 0) return;
    usage->status = FM_AVAILABLE;
    usage->value = (double)(100 * active / total);
    if (active <= 0) { frequency->status = FM_UNAVAILABLE; return; }
    if (knownFrequency) {
        frequency->status = FM_AVAILABLE;
        frequency->value = (double)(weighted / active);
    }
}

FMDevice fm_channel_device(const char *name) {
    if (!name) return FM_DEVICE_UNKNOWN;
    const char *core = name;
    // Known die prefixes: DIE0_PCPU0 and DIE_0_PCPU0 (same for ECPU / GPUPH).
    if (!strncmp(core, "DIE", 3)) {
        core += 3;
        if (*core == '_') core++;
        if (!isdigit((unsigned char)*core)) return FM_DEVICE_UNKNOWN;
        while (isdigit((unsigned char)*core)) core++;
        if (*core++ != '_') return FM_DEVICE_UNKNOWN;
    }
    if (!strcmp(core, "GPUPH")) return FM_DEVICE_GPU;
    if (!strncmp(core, "EACC_", 5)) core += 5;
    else if (!strncmp(core, "PACC", 4)) {
        core += 4;
        if (!isdigit((unsigned char)*core)) return FM_DEVICE_UNKNOWN;
        while (isdigit((unsigned char)*core)) core++;
        if (*core++ != '_') return FM_DEVICE_UNKNOWN;
    }
    FMDevice device;
    if (!strncmp(core, "PCPU", 4)) device = FM_DEVICE_CPU_P;
    else if (!strncmp(core, "ECPU", 4)) device = FM_DEVICE_CPU_E;
    else return FM_DEVICE_UNKNOWN;
    core += 4;
    bool hasIndex = isdigit((unsigned char)*core);
    while (isdigit((unsigned char)*core)) core++;
    if (!strncmp(core, "_CPU", 4)) {
        core += 4;
        if (!isdigit((unsigned char)*core)) return FM_DEVICE_UNKNOWN;
        while (isdigit((unsigned char)*core)) core++;
        hasIndex = true;
    }
    return hasIndex && *core == 0 ? device : FM_DEVICE_UNKNOWN;
}

static int chip_generation(const char *chip) {
    if (!chip || strncmp(chip, "Apple M", 7)) return 0;
    int generation = chip[7] - '0';
    if (generation < 1 || generation > 5 || (chip[8] != 0 && chip[8] != ' ')) return 0;
    const char *suffix = chip + 8;
    if (*suffix && strcmp(suffix, " Pro") && strcmp(suffix, " Max") && strcmp(suffix, " Ultra")) return 0;
    return generation;
}

size_t fm_decode_dvfs(const uint8_t *bytes, size_t length, const char *chip, FMDevice device, double *out, size_t capacity) {
    int generation = chip_generation(chip);
    if (!bytes || !out || !generation || !length || length % 8 || length / 8 > capacity || length / 8 > 64) return 0;
    double divisor = device == FM_DEVICE_GPU || generation <= 3 ? 1000000 : 1000;
    size_t count = 0;
    for (size_t i = 0; i < length; i += 8) {
        uint32_t raw = (uint32_t)bytes[i] | (uint32_t)bytes[i+1] << 8 |
                       (uint32_t)bytes[i+2] << 16 | (uint32_t)bytes[i+3] << 24;
        // GPU's leading zero is the OFF state, not an active DVFS entry.
        if (raw == 0 && i == 0 && device == FM_DEVICE_GPU) continue;
        double mhz = raw / divisor;
        if (mhz <= 0 || mhz > 20000 || (count && mhz <= out[count-1])) return 0;
        out[count++] = mhz;
    }
    return count;
}

static bool cf_string(CFStringRef string, char *out, size_t size) {
    if (!string || CFGetTypeID(string) != CFStringGetTypeID() || !size) return false;
    return CFStringGetCString(string, out, (CFIndex)size, kCFStringEncodingUTF8);
}

static bool property_string(io_registry_entry_t entry, CFStringRef key, char *out, size_t capacity) {
    CFTypeRef property = IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0);
    if (!property) return false;
    bool success = false;
    if (CFGetTypeID(property) == CFStringGetTypeID()) success = cf_string(property, out, capacity);
    else if (CFGetTypeID(property) == CFDataGetTypeID()) {
        CFIndex count = CFDataGetLength(property);
        if (count > 0 && (size_t)count < capacity) {
            memcpy(out, CFDataGetBytePtr(property), (size_t)count);
            out[count] = 0;
            success = true;
        }
    }
    CFRelease(property);
    return success;
}

static void discover_hardware(FMSensors *s) {
    size_t size = sizeof(s->chip);
    if (sysctlbyname("machdep.cpu.brand_string", s->chip, &size, NULL, 0) != 0) s->chip[0] = 0;
    s->chip[sizeof(s->chip)-1] = 0;
    // Try registry even when sysctl is denied. No shell tools or subprocesses.
    io_registry_entry_t root = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/");
    if (root) {
        if (!s->chip[0]) {
            char name[128];
            if (property_string(root, CFSTR("product-name"), name, sizeof(name)) && chip_generation(name)) snprintf(s->chip, sizeof(s->chip), "%s", name);
        }
        IOObjectRelease(root);
    }
    // No registry DVFS association is trusted without observed channel metadata.
}

static double monotonic_seconds(void) {
    struct timespec value;
    clock_gettime(CLOCK_MONOTONIC, &value);
    return value.tv_sec + value.tv_nsec / 1000000000.0;
}

static FMStatus null_status(void) {
    return errno == EPERM || errno == EACCES ? FM_DENIED : FM_UNAVAILABLE;
}

static void release_report(FMSensors *s) {
    if (s->previous) CFRelease(s->previous);
    if (s->subscription) CFRelease(s->subscription);
    if (s->subscribed) CFRelease(s->subscribed);
    s->previous = NULL;
    s->subscription = NULL;
    s->subscribed = NULL;
}

static void report_failure(FMSensors *s, FMStatus status, int32_t error) {
    release_report(s);
    s->reportStatus = status;
    s->reportError = error;
    // Same 30-second ceiling as coordinator private-source failure backoff.
    s->nextReportRetry = monotonic_seconds() + 30;
}

static void subscribe_report(FMSensors *s) {
    CFMutableArrayRef channels = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    CFMutableDictionaryRef desired = NULL;
    CFStringRef groups[] = {CFSTR("CPU Stats"), CFSTR("CPU Stats"), CFSTR("GPU Stats")};
    CFStringRef subgroups[] = {CFSTR("CPU Core Performance States"), CFSTR("CPU Complex Performance States"), CFSTR("GPU Performance States")};
    bool denied = false;
    int32_t error = 0;
    for (size_t i = 0; i < 3; i++) {
        errno = 0;
        CFMutableDictionaryRef found = s->api.copyChannels(groups[i], subgroups[i], 0, 0, 0);
        if (!found) { if (null_status() == FM_DENIED) { denied = true; error = errno; } continue; }
        CFTypeRef array = CFDictionaryGetValue(found, CFSTR("IOReportChannels"));
        if (array && CFGetTypeID(array) == CFArrayGetTypeID()) {
            if (!desired) desired = CFDictionaryCreateMutableCopy(NULL, 0, found);
            CFIndex count = CFArrayGetCount(array);
            if (count > 4096) count = 4096;
            for (CFIndex index = 0; index < count; index++) CFArrayAppendValue(channels, CFArrayGetValueAtIndex(array, index));
        }
        CFRelease(found);
    }
    if (!desired || CFArrayGetCount(channels) == 0) {
        if (desired) CFRelease(desired);
        CFRelease(channels);
        // Null private calls without an OS error are ambiguous, not proof of absent hardware.
        report_failure(s, denied ? FM_DENIED : FM_UNAVAILABLE, error);
        return;
    }
    CFDictionarySetValue(desired, CFSTR("IOReportChannels"), channels);
    CFRelease(channels);
    errno = 0;
    s->subscription = s->api.subscribe(NULL, desired, &s->subscribed, 0, NULL);
    int savedError = errno;
    CFRelease(desired);
    if (!s->subscription || !s->subscribed) {
        report_failure(s, savedError == EPERM || savedError == EACCES ? FM_DENIED : FM_UNAVAILABLE, savedError);
        return;
    }
    s->reportStatus = FM_AVAILABLE;
    s->reportError = 0;
}

static bool load_report(FMSensors *s) {
    s->library = dlopen("/usr/lib/libIOReport.dylib", RTLD_LOCAL | RTLD_NOW);
    if (!s->library) { s->reportStatus = FM_UNSUPPORTED; return false; }
#define LOAD(member, symbol) do { *(void **)(&s->api.member) = dlsym(s->library, symbol); if (!s->api.member) { s->reportStatus = FM_UNSUPPORTED; return false; } } while (0)
    LOAD(copyChannels, "IOReportCopyChannelsInGroup");
    LOAD(subscribe, "IOReportCreateSubscription");
    LOAD(samples, "IOReportCreateSamples");
    LOAD(delta, "IOReportCreateSamplesDelta");
    LOAD(group, "IOReportChannelGetGroup");
    LOAD(subgroup, "IOReportChannelGetSubGroup");
    LOAD(channel, "IOReportChannelGetChannelName");
    LOAD(stateName, "IOReportStateGetNameForIndex");
    LOAD(stateCount, "IOReportStateGetCount");
    LOAD(residency, "IOReportStateGetResidency");
#undef LOAD
    return true;
}

// Aggregate core channels, never double-count the complex and its constituent cores.
typedef struct {
    long double total, active, weighted;
    bool seen, frequencyKnown;
    char sensor[128];
} Aggregate;

static void add_channel(FMSensors *s, CFDictionaryRef channel, FMDevice device, const char *name, Aggregate *aggregate) {
    int32_t count = s->api.stateCount(channel);
    if (count < 1 || count > 256) return;
    FMState states[256];
    char labels[256][128];
    for (int32_t i = 0; i < count; i++) {
        if (!cf_string(s->api.stateName(channel, i), labels[i], sizeof(labels[i]))) return;
        states[i] = (FMState){labels[i], s->api.residency(channel, i)};
    }
    FMReading usage, frequency;
    fm_parse_states(states, (size_t)count, device, NULL, 0, &usage, &frequency);
    if (usage.status != FM_AVAILABLE) return;
    long double total = 0, active = 0;
    for (int32_t i = 0; i < count; i++) {
        total += states[i].residency;
        if (!inactive(states[i].name, device)) active += states[i].residency;
    }
    if (!aggregate->seen) { aggregate->frequencyKnown = true; snprintf(aggregate->sensor, sizeof(aggregate->sensor), "%s", name); }
    aggregate->seen = true;
    aggregate->total += total;
    aggregate->active += active;
    if (active > 0) {
        if (frequency.status != FM_AVAILABLE) aggregate->frequencyKnown = false;
        else aggregate->weighted += active * frequency.value;
    }
}

static void aggregate_readings(Aggregate a, FMReading *usage, FMReading *frequency) {
    *usage = missing(FM_UNSUPPORTED, 0);
    *frequency = missing(FM_UNSUPPORTED, 0);
    if (!a.seen || a.total <= 0) return;
    usage->status = FM_AVAILABLE;
    usage->value = (double)(a.active / a.total * 100);
    snprintf(usage->sensor, sizeof(usage->sensor), "%s (residency aggregate)", a.sensor);
    if (a.active <= 0) frequency->status = FM_UNAVAILABLE;
    else if (a.frequencyKnown) {
        frequency->status = FM_AVAILABLE;
        frequency->value = (double)(a.weighted / a.active);
        snprintf(frequency->sensor, sizeof(frequency->sensor), "%s (active-residency MHz)", a.sensor);
    }
}

static void report_sample(FMSensors *s, FMSnapshot *out) {
    if (s->reportStatus == FM_UNSUPPORTED) return;
    if (!s->subscription) {
        if (monotonic_seconds() < s->nextReportRetry) return;
        subscribe_report(s);
        if (!s->subscription) return;
    }
    errno = 0;
    CFDictionaryRef current = s->api.samples(s->subscription, s->subscribed, NULL);
    if (!current) { int error = errno; report_failure(s, null_status(), error); return; }
    CFDictionaryRef previous = s->previous;
    s->previous = current;
    if (!previous) { s->reportStatus = FM_UNAVAILABLE; return; }
    errno = 0;
    CFDictionaryRef delta = s->api.delta(previous, current, NULL);
    int error = errno;
    CFRelease(previous);
    if (!delta) { report_failure(s, error == EPERM || error == EACCES ? FM_DENIED : FM_UNAVAILABLE, error); return; }
    CFTypeRef channels = CFDictionaryGetValue(delta, CFSTR("IOReportChannels"));
    if (!channels || CFGetTypeID(channels) != CFArrayGetTypeID()) {
        CFRelease(delta);
        report_failure(s, FM_UNAVAILABLE, 0);
        return;
    }
    Aggregate coreP = {0}, coreE = {0}, complexP = {0}, complexE = {0}, gpu = {0};
    CFIndex count = CFArrayGetCount(channels);
    if (count > 4096) count = 4096;
    for (CFIndex i = 0; i < count; i++) {
        CFDictionaryRef channel = CFArrayGetValueAtIndex(channels, i); // borrowed until delta release
        if (!channel || CFGetTypeID(channel) != CFDictionaryGetTypeID()) continue;
        char group[128], subgroup[128], name[128];
        if (!cf_string(s->api.group(channel), group, sizeof(group)) ||
            !cf_string(s->api.subgroup(channel), subgroup, sizeof(subgroup)) ||
            !cf_string(s->api.channel(channel), name, sizeof(name))) continue;
        FMDevice device = fm_channel_device(name);
        if (!strcmp(group, "GPU Stats") && !strcmp(subgroup, "GPU Performance States") && device == FM_DEVICE_GPU) {
            add_channel(s, channel, device, name, &gpu);
        } else if (!strcmp(group, "CPU Stats") && (device == FM_DEVICE_CPU_P || device == FM_DEVICE_CPU_E)) {
            Aggregate *target = NULL;
            if (!strcmp(subgroup, "CPU Core Performance States")) target = device == FM_DEVICE_CPU_P ? &coreP : &coreE;
            else if (!strcmp(subgroup, "CPU Complex Performance States")) target = device == FM_DEVICE_CPU_P ? &complexP : &complexE;
            if (target) add_channel(s, channel, device, name, target);
        }
    }
    aggregate_readings(coreP.seen ? coreP : complexP, &out->cpu_p_usage, &out->cpu_p_frequency);
    aggregate_readings(coreE.seen ? coreE : complexE, &out->cpu_e_usage, &out->cpu_e_frequency);
    aggregate_readings(gpu, &out->gpu_usage, &out->gpu_frequency);
    s->reportStatus = FM_AVAILABLE;
    s->reportError = 0;
    CFRelease(delta);
}

FMSensors *fm_sensors_open(void) {
    FMSensors *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    discover_hardware(s);
    s->smc = fm_smc_open();
    if (load_report(s)) subscribe_report(s);
    return s;
}

void fm_sensors_sample(FMSensors *s, FMSnapshot *out) {
    if (!out) return;
    FMReading initial = missing(s ? s->reportStatus : FM_UNAVAILABLE, s ? s->reportError : kIOReturnNoMemory);
    *out = (FMSnapshot){initial, initial, initial, initial, initial, initial, initial, initial};
    if (!s) return;
    report_sample(s, out);
    // Baseline/failure status may have changed during acquisition.
    FMReading *report[] = {&out->cpu_p_usage, &out->cpu_e_usage, &out->cpu_p_frequency, &out->cpu_e_frequency, &out->gpu_usage, &out->gpu_frequency};
    if (s->reportStatus != FM_AVAILABLE) for (size_t i = 0; i < 6; i++) *report[i] = missing(s->reportStatus, s->reportError);
    fm_smc_sample(s->smc, &out->cpu_temperature, &out->gpu_temperature);
    if (out->cpu_temperature.status != FM_AVAILABLE && out->gpu_temperature.status != FM_AVAILABLE) {
        double now = monotonic_seconds();
        if (s->nextSMCRetry == 0) s->nextSMCRetry = now + 30;
        else if (now >= s->nextSMCRetry) {
            fm_smc_close(s->smc);
            s->smc = fm_smc_open();
            s->nextSMCRetry = now + 30;
            fm_smc_sample(s->smc, &out->cpu_temperature, &out->gpu_temperature);
        }
    } else s->nextSMCRetry = 0;
}

void fm_sensors_reset(FMSensors *s) {
    if (!s) return;
    release_report(s);
    fm_smc_close(s->smc);
    s->smc = fm_smc_open();
    s->nextReportRetry = 0;
    s->nextSMCRetry = 0;
    if (s->api.residency && s->library) { s->reportStatus = FM_UNAVAILABLE; subscribe_report(s); }
}

void fm_sensors_close(FMSensors *s) {
    if (!s) return;
    release_report(s);
    fm_smc_close(s->smc);
    if (s->library) dlclose(s->library);
    free(s);
}

void fm_sensors_chip(FMSensors *s, char *output, size_t capacity) {
    if (output && capacity) snprintf(output, capacity, "%s", s ? s->chip : "");
}
