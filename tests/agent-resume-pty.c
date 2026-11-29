/* Test helper for tests/agent-resume.sh, compiled at test time into a temp dir
 * as an executable named herdr-core (never committed as a binary).
 *
 * agent-resume.zsh acts only in a shell whose parent process is herdr-core. This
 * program is that parent: it starts a command on a new pty, so the command is an
 * interactive shell, types a script into it once the prompt marker has shown,
 * copies everything the shell prints to stdout, and exits with the command's
 * status (3 when the timeout killed it).
 *
 *   herdr-core <script file> <prompt marker> <timeout seconds> <command> [args...]
 */
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/select.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#ifdef __linux__
#include <pty.h>
#else
#include <util.h>
#endif

#define OUTMAX (1 << 20)

int main(int argc, char **argv) {
  if (argc < 5) { fprintf(stderr, "usage: %s script marker timeout command...\n", argv[0]); return 2; }
  FILE *f = fopen(argv[1], "r");
  if (!f) { perror(argv[1]); return 2; }
  char *script = malloc(OUTMAX);
  size_t slen = fread(script, 1, OUTMAX - 1, f);
  fclose(f);
  script[slen] = 0;
  const char *marker = argv[2];
  int timeout = atoi(argv[3]);

  struct winsize ws = {24, 80, 0, 0};
  int master;
  pid_t pid = forkpty(&master, NULL, NULL, &ws);
  if (pid < 0) { perror("forkpty"); return 2; }
  if (pid == 0) { execvp(argv[4], argv + 4); perror(argv[4]); _exit(127); }

  char *out = malloc(OUTMAX);
  size_t olen = 0;
  int sent = 0;
  time_t deadline = time(NULL) + timeout;
  for (;;) {
    fd_set rf;
    FD_ZERO(&rf);
    FD_SET(master, &rf);
    struct timeval tv = {1, 0};
    int r = select(master + 1, &rf, NULL, NULL, &tv);
    if (r < 0 && errno != EINTR) break;
    if (r > 0) {
      char buf[4096];
      ssize_t n = read(master, buf, sizeof buf);
      if (n <= 0) break; /* EIO: the shell is gone */
      fwrite(buf, 1, (size_t)n, stdout);
      fflush(stdout);
      if (olen + (size_t)n < OUTMAX - 1) { memcpy(out + olen, buf, (size_t)n); olen += (size_t)n; out[olen] = 0; }
      if (!sent && strstr(out, marker)) {
        if (write(master, script, slen) < 0) break;
        sent = 1;
      }
    }
    if (time(NULL) > deadline) { kill(pid, SIGKILL); waitpid(pid, NULL, 0); fprintf(stderr, "herdr-core stand-in: timeout\n"); return 3; }
  }
  int status = 0;
  waitpid(pid, &status, 0);
  return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}
