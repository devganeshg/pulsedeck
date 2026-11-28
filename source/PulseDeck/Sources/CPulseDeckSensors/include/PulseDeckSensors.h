#ifndef PULSEDECK_SENSORS_H
#define PULSEDECK_SENSORS_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef enum { FM_AVAILABLE, FM_UNAVAILABLE, FM_UNSUPPORTED, FM_DENIED } FMStatus;
typedef enum { FM_DEVICE_UNKNOWN, FM_DEVICE_CPU_P, FM_DEVICE_CPU_E, FM_DEVICE_GPU } FMDevice;
typedef struct {
    FMStatus status;
    int32_t error;
    double value;
    char sensor[128];
} FMReading;
typedef struct {
    FMReading cpu_p_usage, cpu_e_usage, cpu_p_frequency, cpu_e_frequency;
    FMReading gpu_usage, gpu_frequency, cpu_temperature, gpu_temperature;
} FMSnapshot;
typedef struct FMSensors FMSensors;
// A handle is not reentrant. The Swift owner serializes all access and closes once.
FMSensors *fm_sensors_open(void);
void fm_sensors_sample(FMSensors *, FMSnapshot *);
void fm_sensors_reset(FMSensors *);
void fm_sensors_close(FMSensors *);
void fm_sensors_chip(FMSensors *, char *output, size_t capacity);

// Pure parsers shared by acquisition and the executable test runner.
typedef struct { const char *name; int64_t residency; } FMState;
// Legacy table arguments are ignored: shape is not verified channel metadata.
// Live acquisition passes NULL/0; only explicit Hz/MHz labels yield frequency.
void fm_parse_states(const FMState *, size_t count, FMDevice,
                     const double *untrusted_mhz, size_t frequencies,
                     FMReading *usage, FMReading *frequency);
FMDevice fm_channel_device(const char *);
FMDevice fm_temperature_device(const char *);
bool fm_decode_temperature(const char *type, const uint8_t *, size_t, double *);
size_t fm_decode_dvfs(const uint8_t *, size_t, const char *chip, FMDevice, double *, size_t);
FMStatus fm_status_for_ioreturn(int32_t);
int32_t fm_claude_process_count(void);
#endif
