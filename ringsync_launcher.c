/* Native launcher for RingSync.app: LaunchServices won't start a script as an
 * app's main executable, so this Mach-O just execs auto_sync.sh. Because the app
 * (with NSBluetoothAlwaysUsageDescription) is the responsible process, macOS
 * grants Bluetooth to the script's Python child. */
#include <unistd.h>
#include <stdio.h>
#ifndef SCRIPT
#error "build with -DSCRIPT=\"/path/to/auto_sync.sh\""
#endif
int main(int argc, char **argv) {
    char *args[8] = {"/bin/zsh", SCRIPT, NULL};
    int n = 2;
    for (int i = 1; i < argc && n < 7; i++) args[n++] = argv[i];
    args[n] = NULL;
    execv("/bin/zsh", args);
    perror("execv");
    return 1;
}
