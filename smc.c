#include "smc.h"

#include <IOKit/IOKitLib.h>
#include <mach/mach.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

typedef struct {
    char major;
    char minor;
    char build;
    char reserved[1];
    UInt16 release;
} SMCKeyData_vers_t;

typedef struct {
    UInt16 version;
    UInt16 length;
    UInt32 cpuPLimit;
    UInt32 gpuPLimit;
    UInt32 memPLimit;
} SMCKeyData_pLimitData_t;

typedef struct {
    UInt32 dataSize;
    UInt32 dataType;
    char dataAttributes;
} SMCKeyData_keyInfo_t;

typedef unsigned char SMCBytes_t[32];

typedef struct {
    UInt32 key;
    SMCKeyData_vers_t vers;
    SMCKeyData_pLimitData_t pLimitData;
    SMCKeyData_keyInfo_t keyInfo;
    char result;
    char status;
    char data8;
    UInt32 data32;
    SMCBytes_t bytes;
} SMCKeyData_t;

#define SMC_CMD_READ_BYTES 5
#define SMC_CMD_WRITE_BYTES 6
#define SMC_CMD_READ_KEYINFO 9

#define MAX_FANS 2
#define MAX_TEMPS 160

static const char *kTempKeys[] = {
    "Tp00", "Tp01", "Tp02", "Tp04", "Tp05", "Tp06", "Tp08", "Tp09", "Tp0A",
    "Tp0C", "Tp0D", "Tp0E", "Tp0U", "Tp0V", "Tp0W", "Tp0X", "Tp0Y", "Tp0Z",
    "Tp0a", "Tp0b", "Tp0c", "Tp0d", "Tp0e", "Tp0f", "Tp1A", "Tp1B", "Tp1C",
    "Tp1E", "Tp1F", "Tp1G", "Tp1Q", "Tp1R", "Tp1S", "Tp3O", "Tp3P", "Tp3S",
    "Tp3T", "Tp3W", "Tp3X", "Te04", "Te05", "Te06", "Te08", "Te09", "Te0A",
    "Te0G", "Te0H", "Te0I", "Te0R", "Te0S", "Te0T", "Te0U", "Te0V", "Te0W",
    "Te0X", "Tg0C", "Tg0D", "Tg0G", "Tg0H", "Tg0K", "Tg0L", "Tg0O", "Tg0P",
    "Tg0U", "Tg0V", "Tg0X", "Tg0Y", "Tg0d", "Tg0e", "Tg0j", "Tg0k", "Tg0m",
    "Tg0n", "Ta0p", "Ts00", "Ts01", "Ts02", "Ts04", "Ts05", "Ts06", "Ts08",
    "Ts09", "Ts0A", "Ts0C", "Ts0D", "Ts0E", "Ts0G", "Ts0H", "Ts0I", "Ts0K",
    "Ts0L", "Ts0M", "Ts0O", "Ts0Q", "Ts0R", "Ts0S", "Ts0T", "Ts0U", "Ts0V",
    "Ts0W", "Ts0X", "Ts0h", "Ts0i", "Tm0p", "Tm1p", "Tm2p", "TCMb", "TCMz",
    "TW0P",
};

static io_connect_t conn = 0;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static char errbuf[512];

static int fan_count = 0;
static float fan_actual[MAX_FANS];
static float fan_target[MAX_FANS];
static float fan_min[MAX_FANS];
static float fan_max[MAX_FANS];
static int fan_mode[MAX_FANS];

static int temp_count = 0;
static char temp_keys[MAX_TEMPS][8];
static float temp_values[MAX_TEMPS];

static UInt32 fourcc(const char *s) {
    return ((UInt32)(unsigned char)s[0] << 24) |
           ((UInt32)(unsigned char)s[1] << 16) |
           ((UInt32)(unsigned char)s[2] << 8) |
           (UInt32)(unsigned char)s[3];
}

static void set_err(const char *msg) {
    snprintf(errbuf, sizeof(errbuf), "%s", msg);
}

const char *smc_last_error(void) {
    return errbuf;
}

static kern_return_t smc_call(SMCKeyData_t *in, SMCKeyData_t *out) {
    size_t outSize = sizeof(*out);
    memset(out, 0, sizeof(*out));
    return IOConnectCallStructMethod(conn, 2, in, sizeof(*in), out, &outSize);
}

static int ensure_open(void) {
    if (conn != 0) return 0;
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) {
        set_err("找不到风扇控制器");
        return -1;
    }
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &conn);
    IOObjectRelease(service);
    if (kr != KERN_SUCCESS) {
        conn = 0;
        set_err("无法连接风扇控制器");
        return -1;
    }
    return 0;
}

static int read_key(const char *key, unsigned char *buf, UInt32 *size, int expect_float) {
    SMCKeyData_t in, out;
    memset(&in, 0, sizeof(in));
    in.key = fourcc(key);
    in.data8 = SMC_CMD_READ_KEYINFO;
    if (smc_call(&in, &out) != KERN_SUCCESS || out.result != 0) return -1;
    UInt32 n = out.keyInfo.dataSize;
    if (n == 0 || n > 32) return -1;
    if (expect_float && (n < 4 || out.keyInfo.dataType != fourcc("flt "))) return -1;
    memset(&in, 0, sizeof(in));
    in.key = fourcc(key);
    in.keyInfo.dataSize = n;
    in.data8 = SMC_CMD_READ_BYTES;
    if (smc_call(&in, &out) != KERN_SUCCESS || out.result != 0) return -1;
    memcpy(buf, out.bytes, n);
    *size = n;
    return 0;
}

static int read_float(const char *key, float *out) {
    unsigned char buf[32];
    UInt32 n = 0;
    if (read_key(key, buf, &n, 1) != 0) return -1;
    memcpy(out, buf, 4);
    return 0;
}

static int read_ui8(const char *key, int *out) {
    unsigned char buf[32];
    UInt32 n = 0;
    if (read_key(key, buf, &n, 0) != 0 || n < 1) return -1;
    *out = buf[0];
    return 0;
}

static int write_raw(const char *key, const char *type, const unsigned char *bytes, UInt32 size) {
    SMCKeyData_t in, out;
    memset(&in, 0, sizeof(in));
    in.key = fourcc(key);
    in.data8 = SMC_CMD_WRITE_BYTES;
    in.keyInfo.dataSize = size;
    in.keyInfo.dataType = fourcc(type);
    memcpy(in.bytes, bytes, size);
    if (smc_call(&in, &out) != KERN_SUCCESS) {
        set_err("写入风扇控制器失败");
        return -1;
    }
    if (out.result != 0) {
        snprintf(errbuf, sizeof(errbuf), "风扇控制器拒绝了写入（0x%02x）", (unsigned char)out.result);
        return (int)(unsigned char)out.result;
    }
    return 0;
}

static void fan_key(char out[5], int fan, const char *suffix) {
    out[0] = 'F';
    out[1] = (char)('0' + fan);
    out[2] = suffix[0];
    out[3] = suffix[1];
    out[4] = 0;
}

static int write_mode(int fan, int mode) {
    char key[5];
    fan_key(key, fan, "Md");
    unsigned char byte = (unsigned char)mode;
    int rc = write_raw(key, "ui8 ", &byte, 1);
    if (rc == 0 || mode == 0) return rc == 0 ? 0 : -1;

    int ftst = -1;
    if (read_ui8("Ftst", &ftst) != 0) return -1;
    unsigned char one = 1;
    if (write_raw("Ftst", "ui8 ", &one, 1) != 0) return -1;
    for (int i = 0; i < 25; i++) {
        usleep(200000);
        if (write_raw(key, "ui8 ", &byte, 1) == 0) return 0;
    }
    set_err("系统热管理没有放开风扇控制");
    return -1;
}

static int write_target(int fan, float rpm) {
    char key[5];
    fan_key(key, fan, "Tg");
    unsigned char bytes[4];
    memcpy(bytes, &rpm, 4);
    return write_raw(key, "flt ", bytes, 4) == 0 ? 0 : -1;
}

int smc_refresh(void) {
    pthread_mutex_lock(&lock);
    if (ensure_open() != 0) {
        fan_count = 0;
        temp_count = 0;
        pthread_mutex_unlock(&lock);
        return -1;
    }

    int count = 0;
    if (read_ui8("FNum", &count) != 0 || count < 0) count = 0;
    if (count > MAX_FANS) count = MAX_FANS;
    fan_count = count;

    for (int i = 0; i < fan_count; i++) {
        char key[5];
        fan_actual[i] = -1;
        fan_target[i] = -1;
        fan_min[i] = -1;
        fan_max[i] = -1;
        fan_mode[i] = -1;
        fan_key(key, i, "Ac");
        read_float(key, &fan_actual[i]);
        fan_key(key, i, "Tg");
        read_float(key, &fan_target[i]);
        fan_key(key, i, "Mn");
        read_float(key, &fan_min[i]);
        fan_key(key, i, "Mx");
        read_float(key, &fan_max[i]);
        fan_key(key, i, "Md");
        read_ui8(key, &fan_mode[i]);
    }

    temp_count = 0;
    int key_count = (int)(sizeof(kTempKeys) / sizeof(kTempKeys[0]));
    for (int i = 0; i < key_count && temp_count < MAX_TEMPS; i++) {
        float value = 0;
        if (read_float(kTempKeys[i], &value) != 0) continue;
        if (value < 10.0f || value > 140.0f) continue;
        snprintf(temp_keys[temp_count], sizeof(temp_keys[temp_count]), "%s", kTempKeys[i]);
        temp_values[temp_count] = value;
        temp_count++;
    }

    pthread_mutex_unlock(&lock);
    return 0;
}

int smc_fan_count(void) { return fan_count; }
float smc_fan_actual(int fan) { return fan_actual[fan]; }
float smc_fan_target(int fan) { return fan_target[fan]; }
float smc_fan_min(int fan) { return fan_min[fan]; }
float smc_fan_max(int fan) { return fan_max[fan]; }
int smc_fan_mode(int fan) { return fan_mode[fan]; }
int smc_temp_count(void) { return temp_count; }
const char *smc_temp_key(int index) { return temp_keys[index]; }
float smc_temp_celsius(int index) { return temp_values[index]; }

static int refresh_locked_counts(void) {
    pthread_mutex_unlock(&lock);
    int rc = smc_refresh();
    pthread_mutex_lock(&lock);
    return rc;
}

int smc_set_manual(int rpm) {
    pthread_mutex_lock(&lock);
    if (ensure_open() != 0) {
        pthread_mutex_unlock(&lock);
        return 1;
    }
    if (refresh_locked_counts() != 0 || fan_count < 1) {
        set_err("没有可控制的风扇");
        pthread_mutex_unlock(&lock);
        return 1;
    }
    if (rpm < 500 || rpm > 20000) {
        set_err("转速超出允许范围");
        pthread_mutex_unlock(&lock);
        return 2;
    }

    for (int i = 0; i < fan_count; i++) {
        float mn = fan_min[i];
        float mx = fan_max[i];
        if (mn < 100 || mx < mn || mx > 20000) {
            set_err("读到的风扇转速范围不可用");
            pthread_mutex_unlock(&lock);
            return 1;
        }
        float clamped = (float)rpm;
        if (clamped < mn) clamped = mn;
        if (clamped > mx) clamped = mx;
        if (write_mode(i, 1) != 0) {
            pthread_mutex_unlock(&lock);
            return 1;
        }
        usleep(300000);
        if (write_target(i, clamped) != 0) {
            pthread_mutex_unlock(&lock);
            return 1;
        }
    }

    int confirmed = 0;
    for (int attempt = 0; attempt < 10 && !confirmed; attempt++) {
        usleep(200000);
        pthread_mutex_unlock(&lock);
        smc_refresh();
        pthread_mutex_lock(&lock);
        confirmed = 1;
        for (int i = 0; i < fan_count; i++) {
            float want = (float)rpm;
            if (want < fan_min[i]) want = fan_min[i];
            if (want > fan_max[i]) want = fan_max[i];
            if (fan_mode[i] != 1 || fan_target[i] < want - 50 || fan_target[i] > want + 50) {
                confirmed = 0;
            }
        }
    }
    if (!confirmed) {
        set_err("风扇没有保持在设定转速");
        pthread_mutex_unlock(&lock);
        return 1;
    }
    pthread_mutex_unlock(&lock);
    return 0;
}

int smc_set_auto(void) {
    pthread_mutex_lock(&lock);
    if (ensure_open() != 0) {
        pthread_mutex_unlock(&lock);
        return 1;
    }
    if (refresh_locked_counts() != 0 || fan_count < 1) {
        set_err("没有可控制的风扇");
        pthread_mutex_unlock(&lock);
        return 1;
    }
    for (int i = 0; i < fan_count; i++) {
        if (write_mode(i, 0) != 0) {
            pthread_mutex_unlock(&lock);
            return 1;
        }
    }
    int ftst = -1;
    if (read_ui8("Ftst", &ftst) == 0) {
        unsigned char zero = 0;
        write_raw("Ftst", "ui8 ", &zero, 1);
    }

    int confirmed = 0;
    for (int attempt = 0; attempt < 10 && !confirmed; attempt++) {
        usleep(200000);
        pthread_mutex_unlock(&lock);
        smc_refresh();
        pthread_mutex_lock(&lock);
        confirmed = 1;
        for (int i = 0; i < fan_count; i++) {
            if (fan_mode[i] != 0) confirmed = 0;
        }
    }
    if (!confirmed) {
        set_err("没有回到自动模式");
        pthread_mutex_unlock(&lock);
        return 1;
    }
    pthread_mutex_unlock(&lock);
    return 0;
}
