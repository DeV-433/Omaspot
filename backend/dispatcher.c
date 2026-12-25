// Omaspot NetworkManager dispatcher. Only the root-owned executable and
// its appended approval record are trusted. Never load user configuration.
// Core startup, verification and rule batching use libc only; libnm is loaded
// lazily inside live() so unrelated NetworkManager events avoid mapping it.
#define _GNU_SOURCE
#include <NetworkManager.h>
#include <arpa/inet.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <limits.h>
#include <linux/openat2.h>
#include <linux/rtnetlink.h>
#include <net/if.h>
#include <poll.h>
#include <pwd.h>
#include <signal.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define ROOT "/etc/NetworkManager/dispatcher.d"
#define PLUGIN "io.github.devanshu.omaspot"
#define COUNT 5
#define CMD_TIMEOUT_MS 4000
#define RULE_MAX 256

static uid_t uid;
static char wifi[16], uplink[16], uuid[37];
static size_t wifi_len;
static char target[128], state[64];

static bool same(const char *a, const char *b) { return a && b && strcmp(a, b) == 0; }

static bool is_hex_lower(char c) {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
}

static bool uuid_valid(const char *s) {
    if (!s || strlen(s) != 36)
        return false;
    for (size_t i = 0; i < 36; i++) {
        if (i == 8 || i == 13 || i == 18 || i == 23) {
            if (s[i] != '-')
                return false;
        } else if (!is_hex_lower(s[i])) {
            return false;
        }
    }
    return true;
}

static bool read_all_fd(int fd, char *buf, size_t cap, size_t *out_len) {
    size_t total = 0;
    while (total < cap) {
        ssize_t n = read(fd, buf + total, cap - total);
        if (n < 0) {
            if (errno == EINTR)
                continue;
            return false;
        }
        if (n == 0)
            break;
        total += (size_t)n;
    }
    if (out_len)
        *out_len = total;
    return true;
}

static bool write_all_fd(int fd, const char *buf, size_t len) {
    size_t off = 0;
    while (off < len) {
        ssize_t n = write(fd, buf + off, len - off);
        if (n < 0) {
            if (errno == EINTR)
                continue;
            return false;
        }
        off += (size_t)n;
    }
    return true;
}

static bool read_file(const char *path, char *buf, size_t cap) {
    if (cap < 2)
        return false;
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0)
        return false;
    size_t len = 0;
    bool ok = read_all_fd(fd, buf, cap - 1, &len);
    close(fd);
    if (!ok || memchr(buf, 0, len))
        return false;
    while (len > 0 && (buf[len - 1] == '\n' || buf[len - 1] == '\r' ||
                       buf[len - 1] == ' ' || buf[len - 1] == '\t'))
        len--;
    buf[len] = 0;
    return true;
}

static bool drop(const char *path) { return unlink(path) == 0 || errno == ENOENT; }

static bool publish(const char *path, const char *value) {
    char line[256], tmp[128];
    int n = snprintf(line, sizeof line, "%s\n", value);
    int t = snprintf(tmp, sizeof tmp, "%s.new", path);
    if (n < 0 || (size_t)n >= sizeof line || t < 0 || (size_t)t >= sizeof tmp)
        return false;
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0644);
    if (fd < 0)
        return false;
    bool ok = write_all_fd(fd, line, (size_t)n);
    bool closed = close(fd) == 0;
    if (!ok || !closed || rename(tmp, path) != 0) {
        unlink(tmp);
        return false;
    }
    return true;
}

static int64_t monotonic_ms(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0)
        return 0;
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static bool parse_nonneg_i64(const char *s, int64_t max_val, int64_t *out) {
    if (!s || *s < '0' || *s > '9')
        return false;
    for (const char *p = s; *p; p++) {
        if (*p < '0' || *p > '9')
            return false;
    }
    errno = 0;
    char *end = NULL;
    long long v = strtoll(s, &end, 10);
    if (errno || !end || *end != 0 || v < 0 || (int64_t)v > max_val)
        return false;
    *out = (int64_t)v;
    return true;
}

// Compact FIPS 180-4 SHA-256 for unprivileged setup verification.
typedef struct {
    uint32_t h[8];
    uint64_t bits;
    uint8_t buf[64];
    size_t len;
} Sha256;

static const uint32_t SHA256_K[64] = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};

static uint32_t rotr32(uint32_t x, unsigned n) { return (x >> n) | (x << (32 - n)); }

static void sha256_block(Sha256 *ctx, const uint8_t blk[64]) {
    uint32_t w[64];
    for (int i = 0; i < 16; i++)
        w[i] = ((uint32_t)blk[i * 4] << 24) | ((uint32_t)blk[i * 4 + 1] << 16) |
               ((uint32_t)blk[i * 4 + 2] << 8) | (uint32_t)blk[i * 4 + 3];
    for (int i = 16; i < 64; i++) {
        uint32_t s0 = rotr32(w[i - 15], 7) ^ rotr32(w[i - 15], 18) ^ (w[i - 15] >> 3);
        uint32_t s1 = rotr32(w[i - 2], 17) ^ rotr32(w[i - 2], 19) ^ (w[i - 2] >> 10);
        w[i] = w[i - 16] + s0 + w[i - 7] + s1;
    }
    uint32_t a = ctx->h[0], b = ctx->h[1], c = ctx->h[2], d = ctx->h[3];
    uint32_t e = ctx->h[4], f = ctx->h[5], g = ctx->h[6], h = ctx->h[7];
    for (int i = 0; i < 64; i++) {
        uint32_t S1 = rotr32(e, 6) ^ rotr32(e, 11) ^ rotr32(e, 25);
        uint32_t ch = (e & f) ^ ((~e) & g);
        uint32_t t1 = h + S1 + ch + SHA256_K[i] + w[i];
        uint32_t S0 = rotr32(a, 2) ^ rotr32(a, 13) ^ rotr32(a, 22);
        uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
        uint32_t t2 = S0 + maj;
        h = g;
        g = f;
        f = e;
        e = d + t1;
        d = c;
        c = b;
        b = a;
        a = t1 + t2;
    }
    ctx->h[0] += a;
    ctx->h[1] += b;
    ctx->h[2] += c;
    ctx->h[3] += d;
    ctx->h[4] += e;
    ctx->h[5] += f;
    ctx->h[6] += g;
    ctx->h[7] += h;
}

static void sha256_init(Sha256 *ctx) {
    static const uint32_t init[8] = {0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                                     0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19};
    memcpy(ctx->h, init, sizeof init);
    ctx->bits = 0;
    ctx->len = 0;
}

static void sha256_update(Sha256 *ctx, const uint8_t *data, size_t len) {
    ctx->bits += (uint64_t)len * 8;
    while (len > 0) {
        size_t take = 64 - ctx->len;
        if (take > len)
            take = len;
        memcpy(ctx->buf + ctx->len, data, take);
        ctx->len += take;
        data += take;
        len -= take;
        if (ctx->len == 64) {
            sha256_block(ctx, ctx->buf);
            ctx->len = 0;
        }
    }
}

static void sha256_hex(Sha256 *ctx, char out[65]) {
    ctx->buf[ctx->len++] = 0x80;
    if (ctx->len > 56) {
        memset(ctx->buf + ctx->len, 0, 64 - ctx->len);
        sha256_block(ctx, ctx->buf);
        ctx->len = 0;
    }
    memset(ctx->buf + ctx->len, 0, 56 - ctx->len);
    for (int i = 0; i < 8; i++)
        ctx->buf[56 + i] = (uint8_t)(ctx->bits >> (56 - i * 8));
    sha256_block(ctx, ctx->buf);
    static const char hex[] = "0123456789abcdef";
    for (int i = 0; i < 8; i++) {
        for (int j = 0; j < 4; j++) {
            uint8_t byte = (uint8_t)(ctx->h[i] >> (24 - j * 8));
            out[i * 8 + j * 2] = hex[byte >> 4];
            out[i * 8 + j * 2 + 1] = hex[byte & 0x0f];
        }
    }
    out[64] = 0;
}

static bool sha256_file_update(Sha256 *ctx, const char *path) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0)
        return false;
    uint8_t buf[16384];
    for (;;) {
        ssize_t n = read(fd, buf, sizeof buf);
        if (n < 0) {
            if (errno == EINTR)
                continue;
            close(fd);
            return false;
        }
        if (n == 0)
            break;
        sha256_update(ctx, buf, (size_t)n);
    }
    close(fd);
    return true;
}

static bool approval(void) {
    // The installer bounds the final line and validates all tokens.
    char buf[512] = {0};
    int fd = open("/proc/self/exe", O_RDONLY | O_CLOEXEC);
    if (fd < 0)
        return false;
    size_t got = 0;
    bool ok = lseek(fd, -511, SEEK_END) >= 0 && read_all_fd(fd, buf, 511, &got) && got == 511;
    close(fd);
    if (!ok || buf[510] != '\n')
        return false;
    buf[510] = 0;
    char *line = memrchr(buf, '\n', 510);
    if (!line || memchr(line + 1, 0, (size_t)(buf + 510 - (line + 1))) != NULL ||
        sscanf(line + 1, "OMASPOT2 %u %15[a-zA-Z0-9_.-] %15[a-zA-Z0-9_.-] %36[0-9a-f-]", &uid, wifi,
               uplink, uuid) != 4 ||
        !uid || same(wifi, uplink) || !uuid_valid(uuid))
        return false;
    wifi_len = strlen(wifi);
    snprintf(target, sizeof target, ROOT "/90-omaspot-%u", uid);
    snprintf(state, sizeof state, "/run/omaspot-%u", uid);
    return true;
}

// Unprivileged warm-start check. Hash only during setup verification,
// never on unrelated network events.
static bool verify(const char *expected, const char *backend) {
    if (geteuid() != uid)
        return false;
    Sha256 source;
    sha256_init(&source);
    const char *files[] = {"dispatcher.c", "dispatcher-setup.py"};
    char path[PATH_MAX];
    for (size_t i = 0; i < sizeof files / sizeof files[0]; i++) {
        int n = snprintf(path, sizeof path, "%s/%s", backend, files[i]);
        if (n < 0 || (size_t)n >= sizeof path || !sha256_file_update(&source, path))
            return false;
    }
    char source_hex[65];
    sha256_hex(&source, source_hex);

    int fd = open("/proc/self/exe", O_RDONLY | O_CLOEXEC);
    if (fd < 0)
        return false;
    struct stat st;
    if (fstat(fd, &st) != 0 || st.st_size < 512) {
        close(fd);
        return false;
    }
    size_t size = (size_t)st.st_size;
    char tail[512];
    size_t tail_len = size < 511 ? size : 511;
    size_t got = 0;
    bool ok = lseek(fd, (off_t)(size - tail_len), SEEK_SET) >= 0 &&
              read_all_fd(fd, tail, tail_len, &got) && got == tail_len && tail[tail_len - 1] == '\n';
    if (!ok) {
        close(fd);
        return false;
    }
    tail[tail_len - 1] = 0;
    char *line = memrchr(tail, '\n', tail_len - 1);
    if (!line) {
        close(fd);
        return false;
    }
    size_t prefix_len = (size - tail_len) + (size_t)(line - tail);
    if (lseek(fd, 0, SEEK_SET) < 0) {
        close(fd);
        return false;
    }
    Sha256 binary;
    sha256_init(&binary);
    uint8_t buf[16384];
    size_t left = prefix_len;
    while (left > 0) {
        size_t want = left < sizeof buf ? left : sizeof buf;
        ssize_t r = read(fd, buf, want);
        if (r < 0) {
            if (errno == EINTR)
                continue;
            close(fd);
            return false;
        }
        if (r == 0) {
            close(fd);
            return false;
        }
        sha256_update(&binary, buf, (size_t)r);
        left -= (size_t)r;
    }
    close(fd);
    char bin_hex[65];
    sha256_hex(&binary, bin_hex);

    char record[512];
    int rn = snprintf(record, sizeof record, "%s %s %s", expected, source_hex, bin_hex);
    return rn > 0 && (size_t)rn < sizeof record && (size_t)rn == strlen(line + 1) &&
           same(line + 1, record);
}

static bool installed(void) {
    struct stat a, b;
    return stat("/proc/self/exe", &a) == 0 && lstat(target, &b) == 0 && a.st_dev == b.st_dev &&
           a.st_ino == b.st_ino && !b.st_uid && !(b.st_mode & 022);
}

static bool missing(void) {
    struct passwd *pw = getpwuid(uid);
    if (!pw || !pw->pw_dir || pw->pw_dir[0] != '/')
        return false;
    char parent[PATH_MAX];
    int n = snprintf(parent, sizeof parent, "%s/.config/omarchy/plugins", pw->pw_dir);
    if (n < 0 || (size_t)n >= sizeof parent)
        return false;
    // Only a missing leaf counts. Refuse symlinks anywhere in the parent path.
    struct open_how how = {.flags = O_PATH | O_DIRECTORY | O_CLOEXEC,
                           .resolve = RESOLVE_NO_SYMLINKS};
    int fd = (int)syscall(SYS_openat2, AT_FDCWD, parent, &how, sizeof how);
    if (fd < 0)
        return false;
    struct stat st;
    bool absent = fstatat(fd, PLUGIN, &st, AT_SYMLINK_NOFOLLOW) < 0 && errno == ENOENT;
    close(fd);
    return absent;
}

// Lazily resolved libnm/GLib API table. Keep the dlopen handle open for the
// lifetime of the process so LeakSanitizer/ASan can symbolize cleanly.
typedef struct {
    void *handle;
    __typeof__(nm_client_new) *client_new;
    __typeof__(nm_client_get_dbus_connection) *client_get_dbus_connection;
    __typeof__(nm_client_get_dbus_name_owner) *client_get_dbus_name_owner;
    __typeof__(nm_client_get_main_context) *client_get_main_context;
    __typeof__(nm_client_get_nm_running) *client_get_nm_running;
    __typeof__(nm_client_get_device_by_iface) *client_get_device_by_iface;
    __typeof__(nm_device_get_device_type) *device_get_device_type;
    __typeof__(nm_device_wifi_get_mode) *device_wifi_get_mode;
    __typeof__(nm_device_get_active_connection) *device_get_active_connection;
    __typeof__(nm_active_connection_get_uuid) *ac_get_uuid;
    __typeof__(nm_active_connection_get_state) *ac_get_state;
    __typeof__(nm_active_connection_get_connection) *ac_get_connection;
    __typeof__(nm_connection_get_setting_wireless) *conn_get_wireless;
    __typeof__(nm_connection_get_setting_ip4_config) *conn_get_ip4;
    __typeof__(nm_connection_get_setting_connection) *conn_get_settings;
    __typeof__(nm_setting_wireless_get_mode) *wireless_get_mode;
    __typeof__(nm_setting_ip_config_get_method) *ip4_get_method;
    __typeof__(nm_setting_connection_get_interface_name) *settings_get_iface;
    __typeof__(nm_setting_connection_get_num_permissions) *settings_get_num_perms;
    __typeof__(nm_setting_connection_get_permission) *settings_get_perm;
    __typeof__(nm_object_get_path) *object_get_path;
    __typeof__(g_object_unref) *object_unref;
    __typeof__(g_dbus_connection_call_sync) *dbus_call_sync;
    __typeof__(g_variant_unref) *variant_unref;
    __typeof__(g_main_context_pending) *ctx_pending;
    __typeof__(g_main_context_iteration) *ctx_iteration;
} NmApi;

static NmApi nm;

static bool load_nm(void) {
    if (nm.handle)
        return true;
    void *h = dlopen("libnm.so.0", RTLD_LAZY | RTLD_LOCAL);
    if (!h)
        return false;
#define LOAD(field, sym)                                                                           \
    do {                                                                                           \
        void *p = dlsym(h, sym);                                                                   \
        if (!p)                                                                                    \
            return false;                                                                          \
        memcpy(&nm.field, &p, sizeof p);                                                           \
    } while (0)
    LOAD(client_new, "nm_client_new");
    LOAD(client_get_dbus_connection, "nm_client_get_dbus_connection");
    LOAD(client_get_dbus_name_owner, "nm_client_get_dbus_name_owner");
    LOAD(client_get_main_context, "nm_client_get_main_context");
    LOAD(client_get_nm_running, "nm_client_get_nm_running");
    LOAD(client_get_device_by_iface, "nm_client_get_device_by_iface");
    LOAD(device_get_device_type, "nm_device_get_device_type");
    LOAD(device_wifi_get_mode, "nm_device_wifi_get_mode");
    LOAD(device_get_active_connection, "nm_device_get_active_connection");
    LOAD(ac_get_uuid, "nm_active_connection_get_uuid");
    LOAD(ac_get_state, "nm_active_connection_get_state");
    LOAD(ac_get_connection, "nm_active_connection_get_connection");
    LOAD(conn_get_wireless, "nm_connection_get_setting_wireless");
    LOAD(conn_get_ip4, "nm_connection_get_setting_ip4_config");
    LOAD(conn_get_settings, "nm_connection_get_setting_connection");
    LOAD(wireless_get_mode, "nm_setting_wireless_get_mode");
    LOAD(ip4_get_method, "nm_setting_ip_config_get_method");
    LOAD(settings_get_iface, "nm_setting_connection_get_interface_name");
    LOAD(settings_get_num_perms, "nm_setting_connection_get_num_permissions");
    LOAD(settings_get_perm, "nm_setting_connection_get_permission");
    LOAD(object_get_path, "nm_object_get_path");
    LOAD(object_unref, "g_object_unref");
    LOAD(dbus_call_sync, "g_dbus_connection_call_sync");
    LOAD(variant_unref, "g_variant_unref");
    LOAD(ctx_pending, "g_main_context_pending");
    LOAD(ctx_iteration, "g_main_context_iteration");
#undef LOAD
    nm.handle = h;
    return true;
}

static void live_close(void **client_out) {
    if (client_out && *client_out) {
        nm.object_unref(*client_out);
        *client_out = NULL;
    }
}

static bool live(void **client_out, char *path_out, size_t path_size) {
    if (!load_nm())
        return false;
    NMClient *client = *client_out;
    if (!client) {
        client = nm.client_new(NULL, NULL);
        if (!client)
            return false;
        *client_out = client;
    } else {
        // Order after any signals NetworkManager sent before this recheck.
        GDBusConnection *bus = nm.client_get_dbus_connection(client);
        const char *owner = nm.client_get_dbus_name_owner(client);
        if (!bus || !owner)
            return false;
        GVariant *reply = nm.dbus_call_sync(bus, owner, "/org/freedesktop/NetworkManager",
                                            "org.freedesktop.NetworkManager", "state", NULL, NULL,
                                            G_DBUS_CALL_FLAGS_NO_AUTO_START, 1000, NULL, NULL);
        if (!reply)
            return false;
        nm.variant_unref(reply);
        GMainContext *ctx = nm.client_get_main_context(client);
        while (nm.ctx_pending(ctx))
            nm.ctx_iteration(ctx, FALSE);
        if (!nm.client_get_nm_running(client))
            return false;
    }
    NMDevice *dev = nm.client_get_device_by_iface(client, wifi);
    NMDevice *eth = nm.client_get_device_by_iface(client, uplink);
    if (!dev || !eth || nm.device_get_device_type(dev) != NM_DEVICE_TYPE_WIFI ||
        nm.device_get_device_type(eth) != NM_DEVICE_TYPE_ETHERNET ||
        nm.device_wifi_get_mode((NMDeviceWifi *)dev) != NM_802_11_MODE_AP)
        return false;
    NMActiveConnection *ac = nm.device_get_active_connection(dev);
    if (!ac || !same(nm.ac_get_uuid(ac), uuid) ||
        nm.ac_get_state(ac) != NM_ACTIVE_CONNECTION_STATE_ACTIVATED)
        return false;
    NMRemoteConnection *profile = nm.ac_get_connection(ac);
    if (!profile)
        return false;
    NMConnection *conn = (NMConnection *)profile;
    NMSettingWireless *radio = nm.conn_get_wireless(conn);
    NMSettingIPConfig *ip = nm.conn_get_ip4(conn);
    NMSettingConnection *settings = nm.conn_get_settings(conn);
    const char *type = NULL, *name = NULL;
    struct passwd *pw = getpwuid(uid);
    if (!pw || !radio || !ip || !settings || !same(nm.wireless_get_mode(radio), "ap") ||
        !same(nm.ip4_get_method(ip), "shared") ||
        !same(nm.settings_get_iface(settings), wifi) ||
        nm.settings_get_num_perms(settings) != 1 ||
        !nm.settings_get_perm(settings, 0, &type, &name, NULL) ||
        !same(type, "user") || !same(name, pw->pw_name))
        return false;
    const char *path = nm.object_get_path((NMObject *)ac);
    if (!path)
        return false;
    int n = snprintf(path_out, path_size, "%s", path);
    return n > 0 && (size_t)n < path_size;
}

// Spawn a fixed executable with a bounded monotonic deadline and no shell.
static int run_cmd(const char *const *argv, const char *input, size_t input_len) {
    int in_pipe[2] = {-1, -1};
    if (input && pipe2(in_pipe, O_CLOEXEC) != 0)
        return 2;
    posix_spawn_file_actions_t fa;
    if (posix_spawn_file_actions_init(&fa) != 0) {
        if (input) {
            close(in_pipe[0]);
            close(in_pipe[1]);
        }
        return 2;
    }
    int rc = posix_spawn_file_actions_addopen(&fa, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    if (!rc && input)
        rc = posix_spawn_file_actions_adddup2(&fa, in_pipe[0], STDIN_FILENO);
    static char *const env[] = {"LC_ALL=C", "PATH=/usr/bin", NULL};
    pid_t pid = -1;
    if (!rc)
        rc = posix_spawn(&pid, argv[0], &fa, NULL, (char *const *)argv, env);
    posix_spawn_file_actions_destroy(&fa);
    if (input)
        close(in_pipe[0]);
    if (rc != 0) {
        if (input)
            close(in_pipe[1]);
        return 2;
    }

    int64_t deadline = monotonic_ms() + CMD_TIMEOUT_MS;
    if (input) {
        struct sigaction ign = {.sa_handler = SIG_IGN}, prev;
        sigaction(SIGPIPE, &ign, &prev);
        int flags = fcntl(in_pipe[1], F_GETFL, 0);
        if (flags >= 0)
            fcntl(in_pipe[1], F_SETFL, flags | O_NONBLOCK);
        size_t off = 0;
        while (off < input_len) {
            int64_t rem = deadline - monotonic_ms();
            if (rem <= 0) {
                kill(pid, SIGKILL);
                break;
            }
            struct pollfd pfd = {.fd = in_pipe[1], .events = POLLOUT};
            int pr = poll(&pfd, 1, (int)rem);
            if (pr < 0) {
                if (errno == EINTR)
                    continue;
                break;
            }
            if (pr == 0) {
                kill(pid, SIGKILL);
                break;
            }
            ssize_t w = write(in_pipe[1], input + off, input_len - off);
            if (w < 0) {
                if (errno == EINTR || errno == EAGAIN)
                    continue;
                break;
            }
            off += (size_t)w;
        }
        close(in_pipe[1]);
        sigaction(SIGPIPE, &prev, NULL);
    }

    int pidfd = (int)syscall(SYS_pidfd_open, pid, 0);
    if (pidfd >= 0) {
        for (;;) {
            int64_t rem = deadline - monotonic_ms();
            if (rem <= 0) {
                kill(pid, SIGKILL);
                break;
            }
            struct pollfd pfd = {.fd = pidfd, .events = POLLIN};
            int pr = poll(&pfd, 1, (int)rem);
            if (pr < 0 && errno == EINTR)
                continue;
            if (pr <= 0) {
                kill(pid, SIGKILL);
                break;
            }
            break;
        }
        close(pidfd);
    }
    int status = 0;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR)
            return 2;
    }
    return WIFEXITED(status) ? WEXITSTATUS(status) : 2;
}

// Ask the kernel for the same IPv4 route as the backend's "ip route get".
// A route lookup sends no packets and respects policy routing.
static bool approved_route(void) {
    unsigned int expected = if_nametoindex(uplink);
    if (!expected)
        return false;
    struct {
        struct nlmsghdr header;
        struct rtmsg route;
        struct rtattr dst;
        uint32_t address;
    } request = {
        .header = {.nlmsg_len = sizeof request,
                   .nlmsg_type = RTM_GETROUTE,
                   .nlmsg_flags = NLM_F_REQUEST,
                   .nlmsg_seq = 1},
        .route = {.rtm_family = AF_INET, .rtm_dst_len = 32},
        .dst = {.rta_len = RTA_LENGTH(sizeof(uint32_t)), .rta_type = RTA_DST},
        .address = htonl(0x01010101),
    };
    struct sockaddr_nl peer = {.nl_family = AF_NETLINK};
    socklen_t len = sizeof peer;
    struct timeval timeout = {.tv_sec = 1};
    int fd = socket(AF_NETLINK, SOCK_RAW | SOCK_CLOEXEC, NETLINK_ROUTE);
    if (fd < 0)
        return false;
    union {
        struct nlmsghdr header;
        char bytes[8192];
    } reply;
    ssize_t size = -1;
    if (!setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof timeout) &&
        sendto(fd, &request, sizeof request, 0, (struct sockaddr *)&peer, len) == sizeof request)
        size = recvfrom(fd, &reply, sizeof reply, MSG_TRUNC, (struct sockaddr *)&peer, &len);
    close(fd);
    struct nlmsghdr *msg = &reply.header;
    if (size < 0 || (size_t)size > sizeof reply || len != sizeof peer || peer.nl_pid ||
        !NLMSG_OK(msg, size) || msg->nlmsg_seq != 1 || msg->nlmsg_type != RTM_NEWROUTE ||
        msg->nlmsg_len < NLMSG_LENGTH(sizeof(struct rtmsg)))
        return false;
    struct rtmsg *route = NLMSG_DATA(msg);
    if (route->rtm_family != AF_INET || route->rtm_type != RTN_UNICAST)
        return false;
    int remaining = RTM_PAYLOAD(msg);
    for (struct rtattr *attr = RTM_RTA(route); RTA_OK(attr, remaining);
         attr = RTA_NEXT(attr, remaining))
        if (attr->rta_type == RTA_OIF && RTA_PAYLOAD(attr) == sizeof expected)
            return memcmp(RTA_DATA(attr), &expected, sizeof expected) == 0;
    return false;
}

static bool subnet(char *address_out, size_t cap) {
    if (!approved_route())
        return false;
    // Query the kernel directly. Fail closed on ambiguous addresses or masks.
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces))
        return false;
    char host[INET_ADDRSTRLEN] = {0};
    bool ok = true;
    for (struct ifaddrs *it = interfaces; it; it = it->ifa_next) {
        // getifaddrs reports IPv4 labels as "interface:alias".
        if (!it->ifa_addr || it->ifa_addr->sa_family != AF_INET ||
            strcspn(it->ifa_name, ":") != wifi_len || strncmp(it->ifa_name, wifi, wifi_len) != 0)
            continue;
        const struct sockaddr_in *addr = (const struct sockaddr_in *)it->ifa_addr;
        const struct sockaddr_in *mask = (const struct sockaddr_in *)it->ifa_netmask;
        if (*host || !mask || mask->sin_addr.s_addr != htonl(0xffffff00) ||
            !inet_ntop(AF_INET, &addr->sin_addr, host, sizeof host)) {
            ok = false;
            break;
        }
    }
    freeifaddrs(interfaces);
    if (!ok || !*host)
        return false;
    int n = snprintf(address_out, cap, "%s/24", host);
    return n > 0 && (size_t)n < cap;
}

typedef struct {
    char host[INET_ADDRSTRLEN];
    char net_cidr[INET_ADDRSTRLEN + 4];
    char comment[48];
    char line[COUNT][RULE_MAX];
} RuleSet;

static bool build_rules(const char *address, RuleSet *rs) {
    size_t len = address ? strlen(address) : 0;
    if (len < 4 || len >= INET_ADDRSTRLEN + 3 || strcmp(address + len - 3, "/24") != 0)
        return false;
    memcpy(rs->host, address, len - 3);
    rs->host[len - 3] = 0;
    struct in_addr addr;
    if (inet_pton(AF_INET, rs->host, &addr) != 1 || (ntohl(addr.s_addr) >> 16) != 0x0a2a)
        return false;
    addr.s_addr &= htonl(0xffffff00);
    char net[INET_ADDRSTRLEN];
    if (!inet_ntop(AF_INET, &addr, net, sizeof net))
        return false;
    int n = snprintf(rs->net_cidr, sizeof rs->net_cidr, "%s/24", net);
    if (n < 0 || (size_t)n >= sizeof rs->net_cidr)
        return false;
    n = snprintf(rs->comment, sizeof rs->comment, "omaspot-%s", uuid);
    if (n < 0 || (size_t)n >= sizeof rs->comment)
        return false;
    int r0 = snprintf(rs->line[0], RULE_MAX,
                      "INPUT -i %s -p udp --sport 68 --dport 67 -s 0.0.0.0/32 "
                      "-d 255.255.255.255/32 -m comment --comment %s -j ACCEPT",
                      wifi, rs->comment);
    int r1 = snprintf(rs->line[1], RULE_MAX,
                      "INPUT -i %s -p udp --sport 68 --dport 67 -s %s "
                      "-m comment --comment %s -j ACCEPT",
                      wifi, rs->net_cidr, rs->comment);
    int r2 = snprintf(rs->line[2], RULE_MAX,
                      "INPUT -i %s -p udp --dport 53 -s %s -d %s "
                      "-m comment --comment %s -j ACCEPT",
                      wifi, rs->net_cidr, rs->host, rs->comment);
    int r3 = snprintf(rs->line[3], RULE_MAX,
                      "INPUT -i %s -p tcp --dport 53 -s %s -d %s "
                      "-m comment --comment %s -j ACCEPT",
                      wifi, rs->net_cidr, rs->host, rs->comment);
    int r4 = snprintf(rs->line[4], RULE_MAX,
                      "FORWARD -i %s -o %s -s %s -m comment --comment %s -j ACCEPT",
                      wifi, uplink, rs->net_cidr, rs->comment);
    return r0 > 0 && r0 < RULE_MAX && r1 > 0 && r1 < RULE_MAX && r2 > 0 && r2 < RULE_MAX &&
           r3 > 0 && r3 < RULE_MAX && r4 > 0 && r4 < RULE_MAX;
}

static int firewall(const char *action, const RuleSet *rs, int index) {
    const char *argv[24];
    int i = 0;
    argv[i++] = "/usr/bin/iptables";
    argv[i++] = "-w";
    argv[i++] = "2";
    argv[i++] = action;
    switch (index) {
    case 0:
        argv[i++] = "INPUT";
        argv[i++] = "-i";
        argv[i++] = wifi;
        argv[i++] = "-p";
        argv[i++] = "udp";
        argv[i++] = "--sport";
        argv[i++] = "68";
        argv[i++] = "--dport";
        argv[i++] = "67";
        argv[i++] = "-s";
        argv[i++] = "0.0.0.0/32";
        argv[i++] = "-d";
        argv[i++] = "255.255.255.255/32";
        break;
    case 1:
        argv[i++] = "INPUT";
        argv[i++] = "-i";
        argv[i++] = wifi;
        argv[i++] = "-p";
        argv[i++] = "udp";
        argv[i++] = "--sport";
        argv[i++] = "68";
        argv[i++] = "--dport";
        argv[i++] = "67";
        argv[i++] = "-s";
        argv[i++] = rs->net_cidr;
        break;
    case 2:
    case 3:
        argv[i++] = "INPUT";
        argv[i++] = "-i";
        argv[i++] = wifi;
        argv[i++] = "-p";
        argv[i++] = index == 2 ? "udp" : "tcp";
        argv[i++] = "--dport";
        argv[i++] = "53";
        argv[i++] = "-s";
        argv[i++] = rs->net_cidr;
        argv[i++] = "-d";
        argv[i++] = rs->host;
        break;
    case 4:
        argv[i++] = "FORWARD";
        argv[i++] = "-i";
        argv[i++] = wifi;
        argv[i++] = "-o";
        argv[i++] = uplink;
        argv[i++] = "-s";
        argv[i++] = rs->net_cidr;
        break;
    default:
        return 2;
    }
    argv[i++] = "-m";
    argv[i++] = "comment";
    argv[i++] = "--comment";
    argv[i++] = rs->comment;
    argv[i++] = "-j";
    argv[i++] = "ACCEPT";
    argv[i] = NULL;
    return run_cmd(argv, NULL, 0);
}

static bool batch(const char *action, const RuleSet *rs) {
    char data[2048];
    size_t pos = 0;
    int n = snprintf(data, sizeof data, "*filter\n");
    if (n < 0 || (size_t)n >= sizeof data)
        return false;
    pos = (size_t)n;
    for (int i = 0; i < COUNT; i++) {
        n = snprintf(data + pos, sizeof data - pos, "%s %s\n", action, rs->line[i]);
        if (n < 0 || (size_t)n >= sizeof data - pos)
            return false;
        pos += (size_t)n;
    }
    n = snprintf(data + pos, sizeof data - pos, "COMMIT\n");
    if (n < 0 || (size_t)n >= sizeof data - pos)
        return false;
    pos += (size_t)n;
    static const char *const argv[] = {"/usr/bin/iptables-restore", "--noflush", "-w", "2", NULL};
    return run_cmd(argv, data, pos) == 0;
}

static bool cleanup(void) {
    if (!drop("ready"))
        return false;
    struct stat st;
    if (lstat("address", &st))
        return errno == ENOENT;
    char address[INET_ADDRSTRLEN + 8];
    RuleSet rs;
    if (!read_file("address", address, sizeof address) || !build_rules(address, &rs))
        return false;
    if (!batch("-D", &rs)) {
        bool ok = true;
        for (int i = 0; i < COUNT; i++) {
            int rc = firewall("-D", &rs, i);
            if (rc && (rc != 1 || firewall("-C", &rs, i) != 1))
                ok = false;
        }
        if (!ok)
            return false;
    }
    return drop("address");
}

static bool retire(void) {
    return cleanup() && drop("address.new") && drop("ready.new") && drop("missing.new") &&
           drop("missing") && rmdir(state) == 0;
}

static bool handle(const char *action) {
    // Repeated down events need no D-Bus query once the journal is gone.
    if (same(action, "down") && access("address", F_OK) && errno == ENOENT)
        return drop("ready");
    void *client = NULL;
    char path[256];
    if (!live(&client, path, sizeof path)) {
        live_close(&client);
        return cleanup() && same(action, "down");
    }
    char address[INET_ADDRSTRLEN + 4] = {0};
    RuleSet rs;
    bool has_rules = subnet(address, sizeof address) && build_rules(address, &rs);
    char record[320], ready[320] = {0}, saved[INET_ADDRSTRLEN + 8] = {0};
    int rn = snprintf(record, sizeof record, "%s %s", uuid, path);
    bool record_ok = rn > 0 && (size_t)rn < sizeof record;
    bool have_ready = read_file("ready", ready, sizeof ready);
    bool have_saved = read_file("address", saved, sizeof saved);
    bool current = has_rules && record_ok && have_ready && have_saved && same(record, ready) &&
                   same(saved, address);
    if (same(action, "down")) {
        live_close(&client);
        return current || cleanup();
    }
    // Check the exact rules together. A restore dry run alone misses absent rules.
    if (current && batch("-C", &rs) && (same(action, "reapply") || publish("ready", record))) {
        live_close(&client);
        return true;
    }
    if (!cleanup() || !has_rules || !record_ok || !publish("address", address)) {
        live_close(&client);
        return false;
    }
    // Journal first so the next event can recover even after SIGKILL.
    char again[256] = {0}, now[INET_ADDRSTRLEN + 4] = {0};
    bool ok = batch("-I", &rs) && live(&client, again, sizeof again) && same(path, again) &&
              subnet(now, sizeof now) && same(address, now) && publish("ready", record);
    live_close(&client);
    if (ok)
        return true;
    cleanup();
    return false;
}

static bool dispatch(const char *action, bool plugin_missing) {
    if (same(action, "--retire"))
        return retire();
    if (plugin_missing) {
        if (!cleanup())
            return false;
        int64_t now = monotonic_ms() * 1000, start = 0;
        char s[32];
        if (!read_file("missing", s, sizeof s) || !parse_nonneg_i64(s, now, &start)) {
            char stamp[32];
            int n = snprintf(stamp, sizeof stamp, "%lld", (long long)now);
            return n > 0 && (size_t)n < sizeof stamp && publish("missing", stamp);
        }
        if (now - start >= 60 * 1000000LL && missing())
            return retire() && installed() && unlink(target) == 0;
        return true;
    }
    return drop("missing") && (!action || handle(action));
}

int main(int argc, char **argv) {
    if (!approval())
        return 1;
    if (argc == 2 && same(argv[1], "--probe"))
        return 0;
    if (argc == 4 && same(argv[1], "--verify"))
        return verify(argv[2], argv[3]) ? 0 : 1;
    if (geteuid() != 0 || !installed())
        return 1;
    const char *action = NULL;
    bool plugin_missing = false;
    char marker[96];
    int mn = snprintf(marker, sizeof marker, "%s/missing", state);
    if (mn < 0 || (size_t)mn >= sizeof marker)
        return 1;
    if (argc == 2 && same(argv[1], "--retire")) {
        action = "--retire";
    } else {
        if (argc == 3 && same(argv[1], wifi) &&
            (same(argv[2], "up") || same(argv[2], "down") || same(argv[2], "reapply"))) {
            char journal[96];
            int jn = snprintf(journal, sizeof journal, "%s/address", state);
            if (jn < 0 || (size_t)jn >= sizeof journal)
                return 1;
            if (same(getenv("CONNECTION_UUID"), uuid))
                action = argv[2];
            else if (access(journal, F_OK) == 0)
                action = "down";
        }
        plugin_missing = missing();
        if (!action && !plugin_missing && access(marker, F_OK) != 0)
            return 0;
        // Explicit retirement runs under the installer's lock.
        int lock = open(ROOT, O_DIRECTORY | O_CLOEXEC | O_RDONLY);
        if (lock < 0 || flock(lock, LOCK_EX))
            return 1;
        if (!installed())
            return 0;
    }
    umask(0022);
    if (mkdir(state, 0755) && errno != EEXIST)
        return 1;
    int dir = open(state, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_RDONLY);
    struct stat st;
    if (dir < 0 || fstat(dir, &st) || st.st_uid || (st.st_mode & 022) || fchdir(dir))
        return 1;
    close(dir);
    if (dispatch(action, plugin_missing))
        return 0;
    fprintf(stderr, "Omaspot: event %s failed, check activation and firewall state\n",
            action ? action : "cleanup");
    return 1;
}
