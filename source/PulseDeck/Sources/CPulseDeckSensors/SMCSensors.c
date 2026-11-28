#include "PulseDeckSensors.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <ctype.h>
#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// AppleSMC's naturally aligned, read-only user-client ABI. Never send command 6.
typedef struct { uint8_t major, minor, build, reserved; uint16_t release; } SMCVersion;
typedef struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } SMCLimits;
typedef struct { uint32_t dataSize, dataType; uint8_t dataAttributes; } SMCKeyInfo;
typedef struct {
    uint32_t key;
    SMCVersion vers;
    SMCLimits limits;
    SMCKeyInfo keyInfo;
    uint8_t result, status, data8;
    uint32_t data32;
    uint8_t bytes[32];
} SMCKeyData;
_Static_assert(sizeof(SMCVersion) == 6, "SMCVersion ABI");
_Static_assert(sizeof(SMCLimits) == 16, "SMCLimits ABI");
_Static_assert(sizeof(SMCKeyInfo) == 12, "SMCKeyInfo ABI");
_Static_assert(sizeof(SMCKeyData) == 80 && _Alignof(SMCKeyData) == 4, "SMCKeyData ABI");
_Static_assert(offsetof(SMCKeyData, key) == 0 && offsetof(SMCKeyData, vers) == 4, "SMC header offsets");
_Static_assert(offsetof(SMCKeyData, limits) == 12 && offsetof(SMCKeyData, keyInfo) == 28, "SMC metadata offsets");
_Static_assert(offsetof(SMCKeyData, result) == 40 && offsetof(SMCKeyData, status) == 41 && offsetof(SMCKeyData, data8) == 42, "SMC status offsets");
_Static_assert(offsetof(SMCKeyData, data32) == 44 && offsetof(SMCKeyData, bytes) == 48, "SMC payload offsets");

FMStatus fm_status_for_ioreturn(int32_t code) {
    if (code == kIOReturnSuccess) return FM_AVAILABLE;
    if (code == kIOReturnNotPrivileged || code == kIOReturnNotPermitted ||
        code == kIOReturnNotReadable || code == KERN_NO_ACCESS || code == KERN_PROTECTION_FAILURE) return FM_DENIED;
    if (code == kIOReturnUnsupported || code == kIOReturnNoDevice || code == kIOReturnNotFound) return FM_UNSUPPORTED;
    return FM_UNAVAILABLE;
}

static uint32_t fourcc(const char *s) {
    return (uint32_t)(uint8_t)s[0] << 24 | (uint32_t)(uint8_t)s[1] << 16 |
           (uint32_t)(uint8_t)s[2] << 8 | (uint8_t)s[3];
}

bool fm_decode_temperature(const char *type, const uint8_t *bytes, size_t count, double *value) {
    if (!type || !bytes || !value) return false;
    double result;
    if (!strcmp(type, "flt ") && count == 4) {
        uint32_t bits = (uint32_t)bytes[0] | (uint32_t)bytes[1] << 8 |
                        (uint32_t)bytes[2] << 16 | (uint32_t)bytes[3] << 24;
        float number;
        memcpy(&number, &bits, sizeof(number));
        result = number;
    } else if ((!strcmp(type, "sp78") || !strcmp(type, "fp88")) && count == 2) {
        uint16_t bits = (uint16_t)bytes[0] << 8 | bytes[1];
        result = !strcmp(type, "sp78") ? (double)(int16_t)bits / 256 : (double)bits / 256;
    } else return false;
    if (!isfinite(result) || result < 0 || result > 150) return false;
    *value = result;
    return true;
}

FMDevice fm_temperature_device(const char *key) {
    if (!key || strlen(key) != 4) return FM_DEVICE_UNKNOWN;
    // Conservative known-key fallback, not an attribution of every T* key.
    // Tp/Te/Tg association is corroborated by macmon's SMC source (MIT).
    // Report the literal key and "associated" label: this is not calibrated die temperature.
    const char *cpuP[] = {"Tp09", "Tp0D", "Tp0H", "Tp0L", "TC0P"};
    const char *cpuE[] = {"Te05", "Te0L"};
    const char *gpu[] = {"Tg0D", "Tg0F", "Tg0H", "Tg0L", "Tg0f"};
    for (size_t i = 0; i < sizeof(cpuP)/sizeof(*cpuP); i++) if (!strcmp(key, cpuP[i])) return FM_DEVICE_CPU_P;
    for (size_t i = 0; i < sizeof(cpuE)/sizeof(*cpuE); i++) if (!strcmp(key, cpuE[i])) return FM_DEVICE_CPU_E;
    for (size_t i = 0; i < sizeof(gpu)/sizeof(*gpu); i++) if (!strcmp(key, gpu[i])) return FM_DEVICE_GPU;
    return FM_DEVICE_UNKNOWN;
}

typedef struct { char key[5]; SMCKeyInfo info; FMDevice device; } TemperatureKey;
typedef struct {
    io_connect_t connection;
    FMStatus status;
    int32_t error;
    TemperatureKey keys[32];
    size_t count;
} SMCSensors;

static FMStatus call(SMCSensors *s, SMCKeyData *input, SMCKeyData *output, int32_t *error) {
    memset(output, 0, sizeof(*output));
    size_t length = sizeof(*output);
    kern_return_t code = IOConnectCallStructMethod(s->connection, 2, input, sizeof(*input), output, &length);
    *error = code;
    if (code != kIOReturnSuccess) return fm_status_for_ioreturn(code);
    if (length != sizeof(*output)) { *error = kIOReturnUnderrun; return FM_UNAVAILABLE; }
    if (output->result != 0) { *error = output->result; return FM_UNAVAILABLE; }
    return FM_AVAILABLE;
}

static FMStatus metadata(SMCSensors *s, const char *key, SMCKeyInfo *info, int32_t *error) {
    SMCKeyData input = {0}, output;
    input.key = fourcc(key);
    input.data8 = 9;
    FMStatus status = call(s, &input, &output, error);
    if (status != FM_AVAILABLE) return status;
    if (output.keyInfo.dataSize < 1 || output.keyInfo.dataSize > 32) { *error = kIOReturnBadArgument; return FM_UNAVAILABLE; }
    *info = output.keyInfo;
    return FM_AVAILABLE;
}

static FMStatus read_key(SMCSensors *s, const char *key, SMCKeyInfo info, uint8_t bytes[32], int32_t *error) {
    if (info.dataSize < 1 || info.dataSize > 32) return FM_UNAVAILABLE;
    SMCKeyData input = {0}, output;
    input.key = fourcc(key);
    input.keyInfo = info;
    input.data8 = 5;
    FMStatus status = call(s, &input, &output, error);
    if (status == FM_AVAILABLE) memcpy(bytes, output.bytes, info.dataSize);
    return status;
}

static void add_key(SMCSensors *s, const char *key) {
    FMDevice device = fm_temperature_device(key);
    if (device == FM_DEVICE_UNKNOWN || s->count == 32) return;
    for (size_t i = 0; i < s->count; i++) if (!strcmp(s->keys[i].key, key)) return;
    SMCKeyInfo info;
    int32_t error = 0;
    FMStatus status = metadata(s, key, &info, &error);
    if (status == FM_DENIED) { s->status = status; s->error = error; }
    if (status != FM_AVAILABLE) return;
    char type[5] = {(char)(info.dataType >> 24), (char)(info.dataType >> 16), (char)(info.dataType >> 8), (char)info.dataType, 0};
    if ((strcmp(type, "flt ") || info.dataSize != 4) &&
        ((strcmp(type, "sp78") && strcmp(type, "fp88")) || info.dataSize != 2)) return;
    TemperatureKey *entry = &s->keys[s->count++];
    memcpy(entry->key, key, 5);
    entry->device = device;
    entry->info = info;
}

void *fm_smc_open(void) {
    SMCSensors *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    s->status = FM_UNAVAILABLE;
    io_iterator_t iterator = 0;
    errno = 0;
    kern_return_t code = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSMC"), &iterator);
    if (code != kIOReturnSuccess) { s->status = fm_status_for_ioreturn(code); s->error = code; return s; }
    io_service_t service = IOIteratorNext(iterator);
    IOObjectRelease(iterator);
    if (!service) { s->status = FM_UNSUPPORTED; return s; }
    code = IOServiceOpen(service, mach_task_self(), 0, &s->connection);
    IOObjectRelease(service);
    if (code != kIOReturnSuccess) { s->connection = 0; s->status = fm_status_for_ioreturn(code); s->error = code; return s; }
    s->status = FM_UNSUPPORTED;
    // Enumerate once, bounded even if #KEY is corrupt. Never repeat per sample.
    SMCKeyInfo info;
    uint8_t bytes[32] = {0};
    int32_t error = 0;
    FMStatus status = metadata(s, "#KEY", &info, &error);
    if (status == FM_AVAILABLE && info.dataSize == 4) {
        status = read_key(s, "#KEY", info, bytes, &error);
        if (status == FM_AVAILABLE) {
            uint32_t count = (uint32_t)bytes[0] << 24 | (uint32_t)bytes[1] << 16 | (uint32_t)bytes[2] << 8 | bytes[3];
            if (count > 4096) count = 4096;
            for (uint32_t index = 0; index < count; index++) {
                SMCKeyData input = {0}, output;
                input.data8 = 8;
                input.data32 = index;
                status = call(s, &input, &output, &error);
                if (status != FM_AVAILABLE) break;
                char key[5] = {(char)(output.key >> 24), (char)(output.key >> 16), (char)(output.key >> 8), (char)output.key, 0};
                add_key(s, key);
            }
        }
    }
    if (status == FM_DENIED) { s->status = status; s->error = error; }
    // Firmware may not allow enumeration even though individual reads work.
    const char *fallback[] = {"Tp09", "Tp0D", "Tp0H", "Tp0L", "Te05", "Te0L", "TC0P", "Tg0D", "Tg0F", "Tg0H", "Tg0L", "Tg0f"};
    if (s->status != FM_DENIED) for (size_t i = 0; i < sizeof(fallback)/sizeof(*fallback); i++) add_key(s, fallback[i]);
    return s;
}

static FMReading missing(FMStatus status, int32_t error) {
    FMReading result = {0};
    result.status = status;
    result.error = error;
    return result;
}

void fm_smc_sample(void *handle, FMReading *cpu, FMReading *gpu) {
    SMCSensors *s = handle;
    *cpu = *gpu = missing(s ? s->status : FM_UNAVAILABLE, s ? s->error : kIOReturnNoMemory);
    if (!s || !s->connection || s->status == FM_DENIED) return;
    // Select the first valid known sensor for each device, preserving its exact key.
    // Do not average unrelated sensors or claim a package/die maximum.
    for (size_t i = 0; i < s->count; i++) {
        TemperatureKey *entry = &s->keys[i];
        FMReading *reading = entry->device == FM_DEVICE_GPU ? gpu : cpu;
        if (reading->status == FM_AVAILABLE) continue;
        uint8_t bytes[32];
        int32_t error = 0;
        FMStatus status = read_key(s, entry->key, entry->info, bytes, &error);
        if (status != FM_AVAILABLE) { *reading = missing(status, error); continue; }
        char type[5] = {(char)(entry->info.dataType >> 24), (char)(entry->info.dataType >> 16), (char)(entry->info.dataType >> 8), (char)entry->info.dataType, 0};
        double value;
        if (!fm_decode_temperature(type, bytes, entry->info.dataSize, &value)) { *reading = missing(FM_UNAVAILABLE, 0); continue; }
        *reading = missing(FM_AVAILABLE, 0);
        reading->value = value;
        snprintf(reading->sensor, sizeof(reading->sensor), "%s-associated SMC key %s (%s; uncalibrated)", entry->device == FM_DEVICE_GPU ? "GPU" : "CPU", entry->key, type);
    }
}

void fm_smc_close(void *handle) {
    SMCSensors *s = handle;
    if (!s) return;
    if (s->connection) IOServiceClose(s->connection);
    free(s);
}
