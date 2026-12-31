#!/usr/bin/env bash
# Self-check for the native mobile menu bridge (src/native_menu.c, menu_i18n.c)
# and JSON serialization / queue / menu_choose semantics without a device.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/test.c" <<'C'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "win32hle.h"
#include "input_bridge.h"
#include "native_menu.h"
#include "menu_i18n.h"

static const hle_menu_backend_t *g_backend;
static void (*g_poll)(void);
static char g_last_json[70000];
static int g_show_calls, g_hide_calls, g_chosen_ids[16], g_nchosen;
static int g_touch_bits = -1;

uint32_t g_cur_func, g_eax, g_esp;
ptrdiff_t g_mem_base;
void hle_screen_set_menu_backend(const hle_menu_backend_t *b) { g_backend = b; }
void hle_screen_menu(const hle_menu_item_t *items, int n, void (*chosen)(int id))
{
    if (g_backend && g_backend->open(items, n, chosen)) return;
}
int daytona_input_register_poll(void (*fn)(void)) { g_poll = fn; return 1; }
void daytona_touch_set_bits(int bits) { g_touch_bits = bits; }
void daytona_native_menu_show_ui(const char *json)
{
    g_show_calls++;
    snprintf(g_last_json, sizeof g_last_json, "%s", json ? json : "");
}
void daytona_native_menu_hide_ui(void) { g_hide_calls++; }

static void fake_chosen(int id)
{
    g_chosen_ids[g_nchosen++] = id;
    /* Mirror game_menu.c: choosing a key row re-opens a 1-item prompt. */
    if (id == 77) {
        hle_menu_item_t p[1];
        memset(p, 0, sizeof p);
        p[0].label = "Press a key for Accelerate (Esc cancels)";
        p[0].id = 78;
        hle_screen_menu(p, 1, fake_chosen);
    }
}

#define CHECK(c, m) do { if (!(c)) { fprintf(stderr, "MENU FAIL: %s\n", m); exit(1); } } while (0)

int main(void)
{
    hle_menu_item_t sub[2], root[4];
    memset(sub, 0, sizeof sub);
    memset(root, 0, sizeof root);
    sub[0].label = "sharp"; sub[0].id = 11; sub[0].checked = 1;
    sub[1].label = "crt"; sub[1].id = 12;
    root[0].label = "Scaling: sharp"; root[0].id = 10; root[0].sub = sub; root[0].nsub = 2;
    root[1].label = NULL; /* separator */
    root[2].label = "Fullscreen"; root[2].id = 1000; root[2].checked = 1;
    root[3].label = "Accelerate: X"; root[3].id = 77;

    daytona_native_menu_install();
    CHECK(g_backend != NULL && g_poll != NULL, "backend and poll installed");

    g_backend->open(root, 4, fake_chosen);
    CHECK(g_backend->is_open() == 1, "menu marked open");
    CHECK(g_touch_bits == 0, "virtual touch bits released on open");
    CHECK(g_show_calls == 1, "show_ui called once");
    CHECK(strstr(g_last_json, "画面缩放：清晰") != NULL, "JSON contains Chinese label l");
    CHECK(strstr(g_last_json, "\"c\":1") != NULL, "checked flag serialized");
    CHECK(strstr(g_last_json, "\"id\":1000") == NULL, "Fullscreen id 1000 skipped on mobile");
    CHECK(strstr(g_last_json, "\"sep\":1") != NULL, "separator serialized");

    /* Leaf tap: marks closed before chosen(), callback re-opens prompt. */
    daytona_native_menu_post_choose(77);
    CHECK(g_chosen_ids[0] != 77, "chosen not called before game-thread poll");
    g_poll();
    CHECK(g_nchosen == 1 && g_chosen_ids[0] == 77, "chosen(77) called on poll");
    CHECK(g_show_calls == 2, "re-opened prompt inside chosen callback");
    CHECK(g_backend->is_open() == 1, "menu open again for prompt");
    CHECK(strstr(g_last_json, "请按下新按键：加速（油门）") != NULL, "prompt label translated");

    /* Close event (back gesture) clears open flag without chosen(). */
    daytona_native_menu_notify_closed();
    g_poll();
    CHECK(g_backend->is_open() == 0, "closed after EV_CLOSE");
    CHECK(g_nchosen == 1, "EV_CLOSE does not call chosen");

    /* Direct close from C (hle_screen_menu_close) hides native UI. */
    g_backend->open(root, 4, fake_chosen);
    int hides = g_hide_calls;
    g_backend->close();
    CHECK(g_backend->is_open() == 0 && g_hide_calls == hides + 1, "backend close hides UI");

    /* Non-Chinese fallback for unknown labels keeps English. */
    char b[128];
    CHECK(daytona_menu_label_zh("Something Custom: 42", b, sizeof b) == 0, "unknown label returns 0");

    /* Mobile-only rows added for touch controls and the touch key picker. */
    CHECK(daytona_menu_label_zh("Touch Controls: Auto", b, sizeof b) == 1 &&
          strcmp(b, "触屏按键：自动") == 0, "Touch Controls auto label");
    CHECK(daytona_menu_label_zh("Touch Controls: Off", b, sizeof b) == 1 &&
          strcmp(b, "触屏按键：关闭") == 0, "Touch Controls off label");
    CHECK(daytona_menu_label_zh("Edit Touch Layout", b, sizeof b) == 1 &&
          strcmp(b, "编辑触屏按键布局") == 0, "Edit Touch Layout label");
    CHECK(daytona_menu_label_zh("Choose Key from List", b, sizeof b) == 1 &&
          strcmp(b, "从列表选择按键") == 0, "Choose Key from List label");
    CHECK(daytona_menu_label_zh("Left Arrow", b, sizeof b) == 1 &&
          strcmp(b, "左方向键") == 0, "picker key name label");

    puts("native menu bridge check: OK");
    return 0;
}
C

CC="${CC:-cc}"
# win32hle.h includes recomp_types.h from the pcrecomp runtime headers. Use the
# real header when a pcrecomp checkout is available, otherwise a minimal stub
# (CI's lint job runs standalone checks without pcrecomp).
PCRECOMP_DIR="${PCRECOMP:-/root/pcrecomp-main}"
INC_PCRECOMP=""
for sub in runtime/native32 runtime/recomp32 runtime/compat; do
    if [ -d "$PCRECOMP_DIR/$sub" ]; then
        INC_PCRECOMP="$INC_PCRECOMP -I$PCRECOMP_DIR/$sub"
    fi
done
if [ ! -f "$PCRECOMP_DIR/runtime/recomp32/recomp_types.h" ] &&
   [ ! -f "$PCRECOMP_DIR/runtime/native32/recomp_types.h" ]; then
    mkdir -p "$TMP/stub"
    cat > "$TMP/stub/recomp_types.h" <<'H'
#ifndef STUB_RECOMP_TYPES_H
#define STUB_RECOMP_TYPES_H
#include <stddef.h>
#include <stdint.h>
typedef void (*recomp_func_t)(void);
extern uint32_t g_eax, g_esp;
extern ptrdiff_t g_mem_base;
#define ADDR(a) ((uintptr_t)(uint32_t)(a))
#define MEM8(a)  (*(volatile uint8_t  *)(uintptr_t)(a))
#define MEM16(a) (*(volatile uint16_t *)(uintptr_t)(a))
#define MEM32(a) (*(volatile uint32_t *)(uintptr_t)(a))
#endif
H
    INC_PCRECOMP="-I$TMP/stub"
fi

"$CC" -std=c17 -Wall -Wextra -Werror -DDAYTONA_MENU_SELFTEST \
    -I"$ROOT/src" -I"$ROOT/vendor/win32hle" $INC_PCRECOMP \
    "$ROOT/src/native_menu.c" "$ROOT/src/menu_i18n.c" "$TMP/test.c" \
    -o "$TMP/mcheck"
"$TMP/mcheck"
