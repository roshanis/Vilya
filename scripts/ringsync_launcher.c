/* Native launcher for RingSync.app: LaunchServices won't start a script as an
 * app's main executable, so this Mach-O just execs auto_sync.sh. Because the app
 * (with NSBluetoothAlwaysUsageDescription) is the responsible process, macOS
 * grants Bluetooth to the script's Python child.
 *
 * The app lives in the project folder (<folder>/RingSync.app), so the script is
 * found from the app's own place at run time: <folder>/scripts/auto_sync.sh.
 * No folder path is built into the app. If the project folder is moved, the app
 * moves with it and still finds the script, so it never has to be rebuilt for a
 * move (a rebuilt app is a new app to macOS and asks for Bluetooth again).
 * Only the LaunchAgent, which names the app's place, has to be written again:
 * run ./scripts/autosync_install.sh once in the new place. */
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#ifdef __APPLE__
#include <mach-o/dyld.h>
#endif

#define APP_TAIL "/RingSync.app/Contents/MacOS/RingSync"
#define SCRIPT_TAIL "/scripts/auto_sync.sh"

/* This program's own path, with links resolved. 0 on success. */
static int own_path(char *out) {
    char raw[PATH_MAX];
#ifdef __APPLE__
    uint32_t size = sizeof raw;
    if (_NSGetExecutablePath(raw, &size) != 0) return -1;
#else
    ssize_t n = readlink("/proc/self/exe", raw, sizeof raw - 1);
    if (n < 0) return -1;
    raw[n] = '\0';
#endif
    return realpath(raw, out) ? 0 : -1;
}

int main(int argc, char **argv) {
    char exe[PATH_MAX], script[PATH_MAX];
    if (own_path(exe) != 0) {
        perror("RingSync: cannot find its own place");
        return 1;
    }
    size_t len = strlen(exe), tail = strlen(APP_TAIL);
    if (len <= tail || strcmp(exe + len - tail, APP_TAIL) != 0) {
        fprintf(stderr, "RingSync: expected to run as <project folder>%s, not %s\n", APP_TAIL, exe);
        return 1;
    }
    exe[len - tail] = '\0';  /* now the project folder */
    int written = snprintf(script, sizeof script, "%s%s", exe, SCRIPT_TAIL);
    if (written < 0 || (size_t)written >= sizeof script) {
        fprintf(stderr, "RingSync: the project folder's path is too long\n");
        return 1;
    }
    if (access(script, R_OK) != 0) {
        fprintf(stderr, "RingSync: %s not found. Run ./scripts/autosync_install.sh in the project folder.\n", script);
        return 1;
    }
    char *args[8] = {"/bin/zsh", script, NULL};
    int n = 2;
    for (int i = 1; i < argc && n < 7; i++) args[n++] = argv[i];
    args[n] = NULL;
    execv("/bin/zsh", args);
    perror("execv");
    return 1;
}
