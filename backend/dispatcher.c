// Omaspot NetworkManager dispatcher. Only the root-owned executable and
// its appended approval record are trusted. Never load user configuration.
#define _GNU_SOURCE
#include <NetworkManager.h>
#include <arpa/inet.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <linux/openat2.h>
#include <linux/rtnetlink.h>
#include <net/if.h>
#include <pwd.h>
#include <stdio.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

#define ROOT "/etc/NetworkManager/dispatcher.d"
#define PLUGIN "io.github.devanshu.omaspot"
#define COUNT 5
static uid_t uid;
static char wifi[16], uplink[16], uuid[37];
static char target[128], state[64];

static gboolean same(const char *a, const char *b) { return g_strcmp0(a, b) == 0; }
static char *read_file(const char *path) {
    char *s = NULL;
    if (!g_file_get_contents(path, &s, NULL, NULL))
        return NULL;
    return g_strchomp(s);
}
static gboolean drop(const char *path) { return unlink(path) == 0 || errno == ENOENT; }
static gboolean publish(const char *path, const char *value) {
    g_autofree char *line = g_strconcat(value, "\n", NULL);
    g_autofree char *tmp = g_strconcat(path, ".new", NULL);
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0644);
    if (fd < 0)
        return FALSE;
    gboolean ok = write(fd, line, strlen(line)) == (ssize_t)strlen(line);
    return close(fd) == 0 && ok && rename(tmp, path) == 0;
}

static gboolean approval(void) {
    // The installer bounds the final line and validates all tokens.
    char buf[512] = {0};
    int fd = open("/proc/self/exe", O_RDONLY | O_CLOEXEC);
    if (fd < 0)
        return FALSE;
    gboolean ok = lseek(fd, -511, SEEK_END) >= 0 && read(fd, buf, 511) == 511;
    close(fd);
    if (!ok || buf[510] != '\n')
        return FALSE;
    buf[510] = 0;
    char *line = memrchr(buf, '\n', 510);
    if (!line ||
        sscanf(line + 1, "OMASPOT2 %u %15[a-zA-Z0-9_.-] %15[a-zA-Z0-9_.-] %36[0-9a-f-]", &uid, wifi,
               uplink, uuid) != 4 ||
        !uid || same(wifi, uplink) || !g_uuid_string_is_valid(uuid))
        return FALSE;
    snprintf(target, sizeof target, ROOT "/90-omaspot-%u", uid);
    snprintf(state, sizeof state, "/run/omaspot-%u", uid);
    return TRUE;
}
// Unprivileged warm-start check. Hash only during setup verification,
// never on unrelated network events.
static gboolean verify(const char *expected, const char *backend) {
    if (geteuid() != uid)
        return FALSE;
    g_autoptr(GChecksum) source = g_checksum_new(G_CHECKSUM_SHA256);
    const char *files[] = {"dispatcher.c", "dispatcher-setup.py"};
    for (size_t i = 0; i < G_N_ELEMENTS(files); i++) {
        g_autofree char *path = g_build_filename(backend, files[i], NULL);
        g_autofree char *contents = NULL;
        gsize len;
        if (!g_file_get_contents(path, &contents, &len, NULL))
            return FALSE;
        g_checksum_update(source, (const guchar *)contents, len);
    }
    g_autofree char *data = NULL;
    gsize size = 0;
    if (!g_file_get_contents("/proc/self/exe", &data, &size, NULL) || size < 512)
        return FALSE;
    char *line = memrchr(data, '\n', size - 1);
    if (!line)
        return FALSE;
    g_autofree char *hash =
        g_compute_checksum_for_data(G_CHECKSUM_SHA256, (const guchar *)data, line - data);
    g_autofree char *record =
        g_strdup_printf("\n%s %s %s\n", expected, g_checksum_get_string(source), hash);
    return strlen(record) == size - (gsize)(line - data) && same(line, record);
}

static gboolean installed(void) {
    struct stat a, b;
    return stat("/proc/self/exe", &a) == 0 && lstat(target, &b) == 0 && a.st_dev == b.st_dev &&
           a.st_ino == b.st_ino && !b.st_uid && !(b.st_mode & 022);
}
static gboolean missing(void) {
    struct passwd *pw = getpwuid(uid);
    if (!pw || !g_path_is_absolute(pw->pw_dir))
        return FALSE;
    g_autofree char *parent = g_build_filename(pw->pw_dir, ".config", "omarchy", "plugins", NULL);
    // Only a missing leaf counts. Refuse symlinks anywhere in the parent path.
    struct open_how how = {.flags = O_PATH | O_DIRECTORY | O_CLOEXEC,
                           .resolve = RESOLVE_NO_SYMLINKS};
    int fd = syscall(SYS_openat2, AT_FDCWD, parent, &how, sizeof how);
    if (fd < 0)
        return FALSE;
    struct stat st;
    gboolean absent = fstatat(fd, PLUGIN, &st, AT_SYMLINK_NOFOLLOW) < 0 && errno == ENOENT;
    close(fd);
    return absent;
}

static char *live(void) {
    g_autoptr(NMClient) client = nm_client_new(NULL, NULL);
    if (!client)
        return NULL;
    NMDevice *dev = nm_client_get_device_by_iface(client, wifi);
    NMDevice *eth = nm_client_get_device_by_iface(client, uplink);
    if (!NM_IS_DEVICE_WIFI(dev) || !eth ||
        nm_device_get_device_type(eth) != NM_DEVICE_TYPE_ETHERNET ||
        nm_device_wifi_get_mode(NM_DEVICE_WIFI(dev)) != NM_802_11_MODE_AP)
        return NULL;
    NMActiveConnection *ac = nm_device_get_active_connection(dev);
    if (!ac || !same(nm_active_connection_get_uuid(ac), uuid) ||
        nm_active_connection_get_state(ac) != NM_ACTIVE_CONNECTION_STATE_ACTIVATED)
        return NULL;
    NMRemoteConnection *profile = nm_active_connection_get_connection(ac);
    if (!profile)
        return NULL;
    NMConnection *conn = NM_CONNECTION(profile);
    NMSettingWireless *radio = nm_connection_get_setting_wireless(conn);
    NMSettingIPConfig *ip = nm_connection_get_setting_ip4_config(conn);
    NMSettingConnection *settings = nm_connection_get_setting_connection(conn);
    const char *type = NULL, *name = NULL;
    struct passwd *pw = getpwuid(uid);
    if (!pw || !radio || !ip || !settings || !same(nm_setting_wireless_get_mode(radio), "ap") ||
        !same(nm_setting_ip_config_get_method(ip), "shared") ||
        !same(nm_setting_connection_get_interface_name(settings), wifi) ||
        nm_setting_connection_get_num_permissions(settings) != 1 ||
        !nm_setting_connection_get_permission(settings, 0, &type, &name, NULL) ||
        !same(type, "user") || !same(name, pw->pw_name))
        return NULL;
    return g_strdup(nm_object_get_path(NM_OBJECT(ac)));
}

// Keep hung commands bounded, including a stalled firewall restore.
static gboolean expire(gpointer child) {
    g_subprocess_force_exit(child);
    return G_SOURCE_REMOVE;
}

static void complete(GObject *child, GAsyncResult *result, gpointer data) {
    (void)child;
    GAsyncResult **finished = data;
    *finished = g_object_ref(result);
}

// All arguments are fixed or validated single tokens. No shell expansion.
static int command(const char *cmd, const char *input) {
    g_auto(GStrv) args = g_strsplit(cmd, " ", -1);
    GSubprocessFlags flags = G_SUBPROCESS_FLAGS_STDOUT_SILENCE;
    if (input)
        flags |= G_SUBPROCESS_FLAGS_STDIN_PIPE;
    g_autoptr(GSubprocessLauncher) launcher = g_subprocess_launcher_new(flags);
    char *env[] = {"LC_ALL=C", "PATH=/usr/bin", NULL};
    g_subprocess_launcher_set_environ(launcher, env);
    g_autoptr(GSubprocess) child =
        g_subprocess_launcher_spawnv(launcher, (const char *const *)args, NULL);
    if (!child)
        return 2;
    g_autoptr(GSource) timer = g_timeout_source_new(4000);
    g_source_set_callback(timer, expire, child, NULL);
    g_source_attach(timer, NULL);
    g_autoptr(GAsyncResult) result = NULL;
    g_subprocess_communicate_utf8_async(child, input, NULL, complete, &result);
    while (!result)
        g_main_context_iteration(NULL, TRUE);
    g_source_destroy(timer);
    if (!g_subprocess_communicate_utf8_finish(child, result, NULL, NULL, NULL) ||
        !g_subprocess_get_if_exited(child))
        return 2;
    return g_subprocess_get_exit_status(child);
}
typedef struct ifaddrs InterfaceAddress;
G_DEFINE_AUTOPTR_CLEANUP_FUNC(InterfaceAddress, freeifaddrs)

// Ask the kernel for the same IPv4 route as the backend's "ip route get".
// A route lookup sends no packets and respects policy routing.
static gboolean approved_route(void) {
    unsigned int expected = if_nametoindex(uplink);
    if (!expected)
        return FALSE;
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
        return FALSE;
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
        return FALSE;
    struct rtmsg *route = NLMSG_DATA(msg);
    if (route->rtm_family != AF_INET || route->rtm_type != RTN_UNICAST)
        return FALSE;
    int remaining = RTM_PAYLOAD(msg);
    for (struct rtattr *attr = RTM_RTA(route); RTA_OK(attr, remaining);
         attr = RTA_NEXT(attr, remaining))
        if (attr->rta_type == RTA_OIF && RTA_PAYLOAD(attr) == sizeof expected)
            return memcmp(RTA_DATA(attr), &expected, sizeof expected) == 0;
    return FALSE;
}

static char *subnet(void) {
    if (!approved_route())
        return NULL;
    // Query the kernel directly. Fail closed on ambiguous addresses or masks.
    g_autoptr(InterfaceAddress) interfaces = NULL;
    if (getifaddrs(&interfaces))
        return NULL;
    char host[INET_ADDRSTRLEN] = {0};
    for (InterfaceAddress *it = interfaces; it; it = it->ifa_next) {
        // getifaddrs reports IPv4 labels as "interface:alias".
        if (!it->ifa_addr || it->ifa_addr->sa_family != AF_INET ||
            strcspn(it->ifa_name, ":") != strlen(wifi) || !g_str_has_prefix(it->ifa_name, wifi))
            continue;
        const struct sockaddr_in *addr = (const struct sockaddr_in *)it->ifa_addr;
        const struct sockaddr_in *mask = (const struct sockaddr_in *)it->ifa_netmask;
        if (*host || !mask || mask->sin_addr.s_addr != htonl(0xffffff00) ||
            !inet_ntop(AF_INET, &addr->sin_addr, host, sizeof host))
            return NULL;
    }
    return *host ? g_strconcat(host, "/24", NULL) : NULL;
}

static char **rules(const char *address) {
    if (!address || !g_str_has_suffix(address, "/24"))
        return NULL;
    g_autofree char *host = g_strndup(address, strlen(address) - 3);
    struct in_addr addr;
    if (inet_pton(AF_INET, host, &addr) != 1 || (ntohl(addr.s_addr) >> 16) != 0x0a2a)
        return NULL;
    addr.s_addr &= htonl(0xffffff00);
    char net[INET_ADDRSTRLEN];
    if (!inet_ntop(AF_INET, &addr, net, sizeof net))
        return NULL;
    char **v = g_new0(char *, COUNT + 1);
    v[0] = g_strdup_printf(
        "INPUT -i %s -p udp --sport 68 --dport 67 -s 0.0.0.0/32 -d 255.255.255.255/32", wifi);
    v[1] = g_strdup_printf("INPUT -i %s -p udp --sport 68 --dport 67 -s %s/24", wifi, net);
    for (int i = 2; i <= 3; i++)
        v[i] = g_strdup_printf("INPUT -i %s -p %s --dport 53 -s %s/24 -d %s", wifi,
                               i == 2 ? "udp" : "tcp", net, host);
    v[4] = g_strdup_printf("FORWARD -i %s -o %s -s %s/24", wifi, uplink, net);
    for (int i = 0; i < COUNT; i++) {
        char *base = v[i];
        v[i] = g_strdup_printf("%s -m comment --comment omaspot-%s -j ACCEPT", base, uuid);
        g_free(base);
    }
    return v;
}
static int firewall(const char *action, const char *rule) {
    g_autofree char *cmd = g_strdup_printf("/usr/bin/iptables -w 2 %s %s", action, rule);
    return command(cmd, NULL);
}
static gboolean batch(const char *action, char **v) {
    g_autoptr(GString) data = g_string_new("*filter\n");
    for (int i = 0; i < COUNT; i++)
        g_string_append_printf(data, "%s %s\n", action, v[i]);
    g_string_append(data, "COMMIT\n");
    return command("/usr/bin/iptables-restore --noflush -w 2", data->str) == 0;
}
static gboolean cleanup(void) {
    if (!drop("ready"))
        return FALSE;
    struct stat st;
    if (lstat("address", &st))
        return errno == ENOENT;
    g_autofree char *address = read_file("address");
    g_auto(GStrv) v = rules(address);
    if (!v)
        return FALSE;
    if (!batch("-D", v)) {
        gboolean ok = TRUE;
        for (int i = 0; i < COUNT; i++) {
            int rc = firewall("-D", v[i]);
            if (rc && (rc != 1 || firewall("-C", v[i]) != 1))
                ok = FALSE;
        }
        if (!ok)
            return FALSE;
    }
    return drop("address");
}
static gboolean retire(void) {
    return cleanup() && drop("address.new") && drop("ready.new") && drop("missing.new") &&
           drop("missing") && rmdir(state) == 0;
}

static gboolean handle(const char *action) {
    // Repeated down events need no D-Bus query once the journal is gone.
    if (same(action, "down") && access("address", F_OK) && errno == ENOENT)
        return drop("ready");
    g_autofree char *path = live();
    if (!path) {
        gboolean cleared = cleanup();
        return same(action, "down") && cleared;
    }
    g_autofree char *address = subnet();
    g_auto(GStrv) v = rules(address);
    g_autofree char *record = g_strdup_printf("%s %s", uuid, path);
    g_autofree char *ready = read_file("ready"), *saved = read_file("address");
    gboolean current = v && same(record, ready) && same(saved, address);
    if (same(action, "down"))
        return current || cleanup();
    // Check the exact rules together. A restore dry run alone misses absent rules.
    if (current && batch("-C", v) && (same(action, "reapply") || publish("ready", record)))
        return TRUE;
    if (!cleanup() || !v || !publish("address", address))
        return FALSE;
    // Journal first so the next event can recover even after SIGKILL.
    gboolean ok = batch("-I", v);
    g_autofree char *again = ok ? live() : NULL, *now = again ? subnet() : NULL;
    if (ok && same(path, again) && same(address, now) && publish("ready", record))
        return TRUE;
    cleanup();
    return FALSE;
}
static gboolean dispatch(const char *action) {
    if (same(action, "--retire"))
        return retire();
    if (missing()) {
        if (!cleanup())
            return FALSE;
        gint64 now = g_get_monotonic_time(), start = 0;
        g_autofree char *s = read_file("missing");
        if (!s || !g_ascii_string_to_signed(s, 10, 0, now, &start, NULL)) {
            g_autofree char *stamp = g_strdup_printf("%" G_GINT64_FORMAT, now);
            return publish("missing", stamp);
        }
        if (now - start >= 60 * G_USEC_PER_SEC && missing())
            return retire() && installed() && unlink(target) == 0;
        return TRUE;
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
    g_autofree char *marker = g_build_filename(state, "missing", NULL);
    if (argc == 2 && same(argv[1], "--retire"))
        action = "--retire";
    else {
        if (argc == 3 && same(argv[1], wifi) &&
            (same(argv[2], "up") || same(argv[2], "down") || same(argv[2], "reapply"))) {
            g_autofree char *journal = g_build_filename(state, "address", NULL);
            if (same(getenv("CONNECTION_UUID"), uuid))
                action = argv[2];
            else if (access(journal, F_OK) == 0)
                action = "down";
        }
        if (!action && !missing() && access(marker, F_OK) != 0)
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
    if (dispatch(action))
        return 0;
    g_printerr("Omaspot: event %s failed, check activation and firewall state\n",
               action ? action : "cleanup");
    return 1;
}
