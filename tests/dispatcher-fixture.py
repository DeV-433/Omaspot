"""Replace observations in a private test build. Production has no test switch."""
from pathlib import Path
s = Path("backend/dispatcher.c").read_text()
s = s[:s.index("static char *live(")] + '''
static char *live(void) {
    g_autofree char *link = read_file("/run/link");
    return link && !*link ? g_strdup("/org/freedesktop/NetworkManager/ActiveConnection/42") : NULL;
}

''' + s[s.index("// Keep hung"):]
s = s.replace('const char *rule) {', '''const char *rule) {
    g_autofree char *fault = read_file("/run/fault");
    if (g_str_has_prefix(rule,"FORWARD")) {
        if (same(action,"-I") && same(fault,"kill")) kill(getpid(), SIGKILL);
        if (same(action,fault)) return 2;
    }''').replace('batch(const char *action, char **v) {', '''batch(const char *action, char **v) {
    g_autofree char *fault = read_file("/run/fault");
    if (same(action,"-D") && fault) return FALSE;
    if (same(action,"-I") && (same(fault,"-I") || same(fault,"kill"))) {
        // Simulate interrupted partial writes even on atomic restore backends.
        for (int i=0; i<COUNT; i++) if (firewall(action,v[i])) return FALSE;
        return TRUE;
    }''')
print(s)
