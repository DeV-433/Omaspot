"""Replace observations in a private test build. Production has no test switch."""
from pathlib import Path
s = Path("backend/dispatcher.c").read_text()
s = s[:s.index("// Lazily resolved libnm")] + '''
static void live_close(void **client_out) {
    if (client_out)
        *client_out = NULL;
}

static bool live(void **client_out, char *path_out, size_t path_size) {
    (void)client_out;
    char link[64];
    if (!read_file("/run/link", link, sizeof link) || link[0] != 0)
        return false;
    int n = snprintf(path_out, path_size, "/org/freedesktop/NetworkManager/ActiveConnection/42");
    return n > 0 && (size_t)n < path_size;
}

''' + s[s.index("// Spawn a fixed"):]
s = s.replace('static int firewall(const char *action, const RuleSet *rs, int index) {', '''static int firewall(const char *action, const RuleSet *rs, int index) {
    char fault[32] = {0};
    read_file("/run/fault", fault, sizeof fault);
    if (index == 4) {
        if (same(action, "-I") && same(fault, "kill")) kill(getpid(), SIGKILL);
        if (same(action, fault)) return 2;
    }''').replace('static bool batch(const char *action, const RuleSet *rs) {', '''static bool batch(const char *action, const RuleSet *rs) {
    char fault[32] = {0};
    read_file("/run/fault", fault, sizeof fault);
    if (same(action, "-D") && fault[0] != 0) return false;
    if (same(action, "-I") && (same(fault, "-I") || same(fault, "kill"))) {
        // Simulate interrupted partial writes even on atomic restore backends.
        for (int i = 0; i < COUNT; i++) if (firewall(action, rs, i)) return false;
        return true;
    }''')
print(s)
