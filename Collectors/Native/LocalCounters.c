#include "LocalCounters.h"
#include <errno.h>
#include <fcntl.h>
#include <net/if.h>
#include <net/if_media.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/sockio.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

int ps_media_active(const char *name, int *active) {
    struct ifmediareq media = {0};
    if (strlcpy(media.ifm_name, name, sizeof(media.ifm_name)) >= sizeof(media.ifm_name)) return EINVAL;
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return errno;
    int error = ioctl(fd, SIOCGIFMEDIA, &media) < 0 ? errno : 0;
    close(fd);
    if (error) return error;
    if (!(media.ifm_status & IFM_AVALID)) return ENXIO;
    *active = !!(media.ifm_status & IFM_ACTIVE);
    return 0;
}

int ps_disk_plist(int list_physical, unsigned char *buffer, size_t limit, size_t *written,
                  uint64_t deadline_ns, PSCancelled cancelled, void *context) {
    char *info[] = {"diskutil","info","-plist","/System/Volumes/Data",NULL};
    char *list[] = {"diskutil","list","-plist","physical",NULL};
    char *env[] = {"LC_ALL=C", "PATH=/usr/bin:/bin:/usr/sbin:/sbin", NULL};
    int pair[2];
    if (pipe(pair) < 0) return errno;
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attributes;
    int error = posix_spawn_file_actions_init(&actions);
    if (error) goto close_pipe;
    error = posix_spawnattr_init(&attributes);
    if (error) goto destroy_actions;
    pid_t pid = -1;
    if (!(error = posix_spawnattr_setflags(&attributes, POSIX_SPAWN_CLOEXEC_DEFAULT)) &&
        !(error = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)) &&
        !(error = posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)) &&
        !(error = posix_spawn_file_actions_adddup2(&actions, pair[1], STDOUT_FILENO))) {
        error = posix_spawn(&pid, "/usr/sbin/diskutil", &actions, &attributes, list_physical ? list : info, env);
    }
    posix_spawnattr_destroy(&attributes);
destroy_actions:
    posix_spawn_file_actions_destroy(&actions);
close_pipe:
    close(pair[1]);
    if (error) { close(pair[0]); return error; }

    size_t size = 0;
    int status = 0;
    if (fcntl(pair[0], F_SETFL, O_NONBLOCK) < 0) error = errno;
    while (!error) {
        if (cancelled(context)) { error = ECANCELED; break; }
        if (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) >= deadline_ns) { error = ETIMEDOUT; break; }
        if (size == limit) { error = EFBIG; break; }
        ssize_t n = read(pair[0], buffer + size, limit - size);
        if (n > 0) { size += (size_t)n; continue; }
        if (n < 0 && errno != EAGAIN && errno != EINTR) { error = errno; break; }
        if (n == 0) {
            pid_t result = waitpid(pid, &status, WNOHANG);
            if (result == pid) { pid = -1; break; }
            if (result < 0 && errno != EINTR) { error = errno; if (errno == ECHILD) pid = -1; break; }
            poll(NULL, 0, 5);
        } else {
            struct pollfd pollfd = {pair[0], POLLIN, 0};
            poll(&pollfd, 1, 20);
        }
    }
    if (pid > 0) {
        // This PID remains ours until reaped. Terminate only this invocation.
        kill(pid, SIGKILL);
        while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    }
    close(pair[0]);
    *written = size;
    return error ? error : (WIFEXITED(status) && WEXITSTATUS(status) == 0 ? 0 : EIO);
}
