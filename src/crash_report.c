/*
 * Crash reporter for the recompiled host.
 *
 * A fault can land anywhere: in lifted guest code, in a shim, or in one of the
 * runtime's worker threads (the DirectSound mixer, the SDL audio feeder). When
 * it does, the default handler prints nothing useful and the process is gone
 * before a debugger can be attached. This installs a handler that writes the
 * signal, the guest register file, and a symbolized host backtrace to stderr,
 * so a crash from an unattended headless run is still diagnosable.
 */
#define _GNU_SOURCE
/* Bionic (Android) and Darwin (iOS) have no glibc execinfo.h backtrace(). */
#if !defined(__ANDROID__) && !defined(DAYTONA_IOS)
#include <execinfo.h>
#define DAYTONA_HAVE_BACKTRACE 1
#endif
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "recomp_types.h"

static const char *signal_name(int sig)
{
    switch (sig) {
    case SIGSEGV: return "SIGSEGV";
    case SIGBUS:  return "SIGBUS";
    case SIGFPE:  return "SIGFPE";
    case SIGILL:  return "SIGILL";
    case SIGABRT: return "SIGABRT";
    default:      return "signal";
    }
}

static void write_all(int fd, const char *s, size_t n)
{
    while (n) {
        ssize_t w = write(fd, s, n);
        if (w <= 0)
            return;
        s += w;
        n -= (size_t)w;
    }
}

static void on_fault(int sig, siginfo_t *info, void *ctx)
{
    (void)ctx;
    char buf[512];
    int n = snprintf(buf, sizeof buf,
                     "\n=== [crash] %s (%d) at host address %p ===\n"
                     "guest: eax=%08X ebx=%08X ecx=%08X edx=%08X\n"
                     "guest: esi=%08X edi=%08X ebp=%08X esp=%08X\n",
                     signal_name(sig), sig, info ? info->si_addr : NULL,
                     g_eax, g_ebx, g_ecx, g_edx, g_esi, g_edi, g_ebp, g_esp);
    if (n > 0)
        write_all(STDERR_FILENO, buf, (size_t)n);

#ifdef DAYTONA_HAVE_BACKTRACE
    void *frames[64];
    int count = backtrace(frames, 64);
    backtrace_symbols_fd(frames, count, STDERR_FILENO);
#endif
    write_all(STDERR_FILENO, "=== [crash] end ===\n", 20);

    _exit(128 + sig);
}

void daytona_install_crash_reporter(void)
{
    static char altstack[64 * 1024];
    stack_t ss;
    ss.ss_sp = altstack;
    ss.ss_size = sizeof altstack;
    ss.ss_flags = 0;
    sigaltstack(&ss, NULL); /* a stack overflow must still be reportable */

    struct sigaction sa;
    memset(&sa, 0, sizeof sa);
    sa.sa_sigaction = on_fault;
    sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
    sigemptyset(&sa.sa_mask);

    const int sigs[] = { SIGSEGV, SIGBUS, SIGFPE, SIGILL, SIGABRT };
    for (size_t i = 0; i < sizeof sigs / sizeof sigs[0]; ++i)
        sigaction(sigs[i], &sa, NULL);
}
