/* Remote (browser) keyboard input for interactive sessions.
 *
 * The recompiled game ignores XTEST-injected keys: SDL delivers them to the
 * window, but this port reads its input through win32hle's own key table, so
 * the only path that reaches the game is hle_input_key(). XTEST therefore
 * cannot drive it, which rules out plain VNC and xdotool for human testing.
 *
 * This module opens a tiny line protocol on localhost and turns each line into
 * an hle_input_key() call, i.e. exactly what DAYTONA_INPUT_SCRIPT does, so a
 * browser can drive the game through the same code path the automated tests
 * already prove works.
 *
 * Protocol: one command per line, "<vk> <down>" in decimal, e.g. "88 1" for
 * pressing X (VK 0x58) and "88 0" for releasing it. A second connection
 * replaces the first, so reloading the page never leaves stale keys held.
 *
 * Enabled only when DAYTONA_INPUT_PORT is set.
 */
#define _DEFAULT_SOURCE

#include "remote_input.h"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <unistd.h>

#include "win32hle.h"

static int s_listen = -1;
static volatile int s_running;
static pthread_t s_thread;
static unsigned s_events;

static void handle_line(char *line)
{
    unsigned vk = 0, down = 0;

    if (sscanf(line, "%u %u", &vk, &down) != 2)
        return;
    if (vk > 0xFFu)
        return;
    hle_input_key(down ? 1 : 0, vk, 0);
    ++s_events;
    fprintf(stderr, "[remote] vk=0x%02X %s\n", vk, down ? "down" : "up");
}

static void *remote_thread(void *arg)
{
    char buf[1024];
    size_t len = 0;
    int client = -1;

    (void)arg;
    while (s_running) {
        fd_set rfds;
        struct timeval tv;
        int maxfd = s_listen;
        int ready;

        FD_ZERO(&rfds);
        FD_SET(s_listen, &rfds);
        if (client >= 0) {
            FD_SET(client, &rfds);
            if (client > maxfd) maxfd = client;
        }
        tv.tv_sec = 0;
        tv.tv_usec = 200000;

        ready = select(maxfd + 1, &rfds, NULL, NULL, &tv);
        if (ready <= 0)
            continue;

        if (FD_ISSET(s_listen, &rfds)) {
            int c = accept(s_listen, NULL, NULL);
            if (c >= 0) {
                if (client >= 0)
                    close(client);
                client = c;
                len = 0;
                fprintf(stderr, "[remote] client connected\n");
            }
        }

        if (client >= 0 && FD_ISSET(client, &rfds)) {
            ssize_t n = recv(client, buf + len, sizeof buf - len - 1, 0);
            if (n <= 0) {
                close(client);
                client = -1;
                len = 0;
                fprintf(stderr, "[remote] client gone\n");
                continue;
            }
            len += (size_t)n;
            buf[len] = '\0';
            {
                char *p = buf;
                size_t rest;
                for (;;) {
                    char *nl = strchr(p, '\n');
                    if (!nl) break;
                    *nl = '\0';
                    handle_line(p);
                    p = nl + 1;
                }
                rest = strlen(p);
                memmove(buf, p, rest);
                len = rest;
            }
        }
    }

    if (client >= 0)
        close(client);
    return NULL;
}

void daytona_remote_input_start(void)
{
    const char *s = getenv("DAYTONA_INPUT_PORT");
    struct sockaddr_in addr;
    int on = 1;
    unsigned port;

    if (!s || !*s)
        return;
    port = (unsigned)strtoul(s, NULL, 10);
    if (!port || port > 65535u)
        return;

    s_listen = socket(AF_INET, SOCK_STREAM, 0);
    if (s_listen < 0) {
        fprintf(stderr, "[remote] socket() failed\n");
        return;
    }
    setsockopt(s_listen, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);

    memset(&addr, 0, sizeof addr);
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

    if (bind(s_listen, (struct sockaddr *)&addr, sizeof addr) != 0 ||
        listen(s_listen, 4) != 0) {
        fprintf(stderr, "[remote] cannot listen on 127.0.0.1:%u\n", port);
        close(s_listen);
        s_listen = -1;
        return;
    }

    s_running = 1;
    if (pthread_create(&s_thread, NULL, remote_thread, NULL) != 0) {
        s_running = 0;
        close(s_listen);
        s_listen = -1;
        fprintf(stderr, "[remote] could not start input thread\n");
        return;
    }
    fprintf(stderr, "[remote] keyboard bridge listening on 127.0.0.1:%u\n", port);
}

void daytona_remote_input_stop(void)
{
    if (!s_running)
        return;
    s_running = 0;
    pthread_join(s_thread, NULL);
    if (s_listen >= 0) {
        close(s_listen);
        s_listen = -1;
    }
    fprintf(stderr, "[remote] done: %u key events\n", s_events);
}
