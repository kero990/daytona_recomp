/*
 * The settings menu, opened with a tap of Alt (or F10).
 *
 * The original presents a Win32 menu bar: on a fullscreen window the bar only
 * appears while Alt is held, which is what the 1996 release does. Its items
 * are still in RES_USA.DLL (menus 101/102/103) but are below anything usable
 * today - 12-pixel text, 640x480 assumptions, a pointer the game confines.
 * This replaces the bar with a popup menu over the picture.
 *
 * Two kinds of item live here:
 *
 *   - the game's own commands, sent as WM_COMMAND with the ids from the
 *     original menu templates, so the game applies them itself (clip size,
 *     detail levels, control device). Nothing is reimplemented, nothing drifts.
 *   - settings this host owns: the presenter's scaling, the mixer's gains, and
 *     the hidden-car unlock, which the game reads from DAYTONA.INI.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

#include "win32hle.h"
#include "game_menu.h"
#include "input_bridge.h"
#include "mci.h"
#include "paths.h"
#include "touch_pad.h"
#if defined(__ANDROID__) || defined(DAYTONA_IOS)
#include "native_menu.h"
#endif

#define WM_COMMAND 0x0111

/* Scancodes: SDL2's values are USB HID usage codes. The project does not link
 * SDL itself, so they are spelled out instead of pulling in the header. */
enum { SC_ESC = 41, SC_F10 = 67, SC_LALT = 226, SC_RALT = 230 };

/* Command ids from RES_USA.DLL's menus, kept identical to the originals. */
enum {
    CMD_RESTART = 101, CMD_EXIT = 103,
    CMD_DEV_KEYBOARD = 111, CMD_DEV_PAD = 113, CMD_DEV_HANDLE = 123,
    CMD_BG_HIGH = 452, CMD_BG_LOW = 454, CMD_BG_NONE = 457,
    CMD_SPRITE_HIGH = 458, CMD_SPRITE_MID = 459, CMD_SPRITE_LOW = 460,
    CMD_CLIP_NORMAL = 462, CMD_CLIP_WIDE = 463, CMD_CLIP_VAST = 464,
    CMD_MOTION_FAST = 465, CMD_MOTION_SMOOTH = 466,
    CMD_BG_DISP = 467, CMD_SEETHROUGH = 468,
};

/* Our own ids start above the game's range. */
enum {
    ID_FULLSCREEN = 1000,
    ID_SCALE_0 = 1010, ID_SCALE_N = ID_SCALE_0 + 16,
    ID_WINSIZE_0 = 1060, ID_WINSIZE_N = ID_WINSIZE_0 + 3,
    ID_BARS_BLACK = 1100, ID_BARS_BLUR,
    ID_CLIP_NORMAL = 1200, ID_CLIP_WIDE, ID_CLIP_VAST,
    ID_BG_HIGH = 1210, ID_BG_LOW, ID_BG_NONE,
    ID_SPRITE_HIGH = 1220, ID_SPRITE_MID, ID_SPRITE_LOW,
    ID_MOTION_FAST = 1230, ID_MOTION_SMOOTH,
    ID_BGDISP = 1240, ID_SEETHROUGH,
    ID_VOL_0 = 1300, ID_MUSIC_0 = 1320,
    ID_DEV_KEYBOARD = 1400, ID_DEV_PAD, ID_DEV_HANDLE,
    ID_UNLOCK = 1500, ID_RESTART, ID_EXIT,
    ID_KEY_0 = 1600, ID_KEY_RESET = 1611, ID_KEY_PROMPT,
    ID_TOUCH_AUTO = 1700, ID_TOUCH_ON, ID_TOUCH_OFF, ID_TOUCH_LAYOUT = 1710,
    ID_TOUCH_STEER_DPAD = 1720, ID_TOUCH_STEER_STICK,
    /* Touch key picker rows: id = ID_VK_BASE + Windows VK code (0..255). */
    ID_VK_BASE = 2000,
};

static const char *k_scales[] = { "sharp", "smooth", "crt", "nearest", "integer" };
enum { N_SCALES = sizeof k_scales / sizeof k_scales[0] };

/* Window Size changes only the SDL window, never the guest's 640x480 mode.
 * Preset 0..2 are whole multiples of 640x480 and switch to integer scaling;
 * 3 fills the desktop (0x0 passed to hle_screen_window_size). */
static const int k_win_w[4] = { 640, 1280, 1920, 0 };
static const int k_win_h[4] = { 480, 960, 1440, 0 };
static const char *const k_win_names[4] = { "640x480", "1280x960", "1920x1440", "Fit to desktop" };
static const char *const k_dev_names[3] = { "Keyboard", "PC Pad", "PC Handle" };

static int g_fs = 1, g_bars, g_scale, g_clip, g_bg, g_sprite, g_motion;
static int g_bgdisp = 1, g_seethru, g_vol = 8, g_music = 8, g_device, g_unlock;
static int g_winsize = 1, g_touch_mode = DAYTONA_TOUCH_AUTO, g_touch_steer = DAYTONA_TOUCH_STEER_DPAD;

/* ---- settings this host owns ------------------------------------------- */

/* They live in the player's data directory in a file of their own: the game
 * rewrites DAYTONA.INI from its own state and would drop anything else in it.
 * Same place the game's save goes (see src/paths.c), so one directory holds
 * everything the player owns and the install stays read-only. */
#define CFG_NAME "daytona_recomp.ini"

static void cfg_path(char *out, size_t n)
{
    snprintf(out, n, "%s/%s", daytona_save_dir(), CFG_NAME);
}

static int cfg_get(const char *key, int def)
{
    char path[1024], line[512];
    cfg_path(path, sizeof path);
    FILE *f = fopen(path, "r");
    if (!f)
        return def;
    size_t kl = strlen(key);
    while (fgets(line, sizeof line, f)) {
        if (strncmp(line, key, kl) == 0 && line[kl] == '=') {
            fclose(f);
            return atoi(line + kl + 1);
        }
    }
    fclose(f);
    return def;
}

static void cfg_set(const char *key, int value)
{
    char path[1024];
    cfg_path(path, sizeof path);
    static char buf[8192], out[8192];
    size_t used = 0, o = 0, kl = strlen(key);
    int done = 0;
    FILE *f = fopen(path, "r");
    if (f) {
        used = fread(buf, 1, sizeof buf - 1, f);
        fclose(f);
    }
    buf[used] = 0;
    for (size_t pos = 0; pos < used;) {          /* by length, as ini_set_command */
        char *p = buf + pos;
        char *e = memchr(p, '\n', used - pos);
        size_t len = e ? (size_t)(e - p) + 1 : used - pos;
        if (strncmp(p, key, kl) == 0 && p[kl] == '=') {
            o += (size_t)snprintf(out + o, sizeof out - o, "%s=%d\n", key, value);
            done = 1;
        } else if (o + len < sizeof out) {
            memcpy(out + o, p, len);
            o += len;
        }
        pos += len;
    }
    if (!done)
        o += (size_t)snprintf(out + o, sizeof out - o, "%s=%d\n", key, value);
    f = fopen(path, "w");
    if (f) {
        fwrite(out, 1, o, f);
        fclose(f);
    }
}

/* ---- the game's own INI: the hidden cars ------------------------------- */

/* The 1996 release unlocks its hidden cars from a command recorded on the
 * special pad. The check is a plain string compare at 0x43A3F0: [Config]
 * Command is read and LRCYS / ABXZS / UMAUMA select which cars the next race
 * makes available; 0x44A400 turns that into the car-availability flags
 * 0x11D5A7A and 0x11D5A88. Writing the key is the same door the controller
 * opened, without the controller. */
/* DAYTONA.INI is the game's own file, so it is resolved the way the game
 * resolves ".\DAYTONA.INI": through win32hle, which matches each component
 * without regard to case and sends writes to the player's data directory (the
 * overlay main.c installs). Doing it by hand here would reintroduce exactly the
 * case-sensitivity the runtime exists to hide. */
static void ini_path(char *out, size_t n)
{
    hle_host_path("DAYTONA.INI", out, n);
}

static void ini_write_path(char *out, size_t n)
{
    hle_host_path_for_write("DAYTONA.INI", out, n, 0);
}

static int ini_command_is(const char *want)
{
    char path[1024], line[512];
    ini_path(path, sizeof path);
    FILE *f = fopen(path, "r");
    if (!f)
        return 0;
    int in_config = 0, hit = 0;
    while (fgets(line, sizeof line, f)) {
        char *p = line;
        while (*p == ' ' || *p == '\t')
            p++;
        if (*p == '[') {
            in_config = !strncasecmp(p, "[Config]", 8);
            continue;
        }
        if (in_config && !strncasecmp(p, "Command", 7)) {
            char *eq = strchr(p, '=');
            if (eq) {
                char *v = eq + 1;
                while (*v == ' ' || *v == '\t')
                    v++;
                size_t n = strcspn(v, "\r\n \t");
                hit = n == strlen(want) && !strncasecmp(v, want, n);
            }
        }
    }
    fclose(f);
    return hit;
}

static void ini_set_command(const char *value, int on)
{
    char path[1024];
    ini_path(path, sizeof path);
    static char buf[16384], out[16384];
    size_t used = 0, o = 0;
    int replaced = 0, have_section = 0;
    FILE *f = fopen(path, "r");
    if (f) {
        used = fread(buf, 1, sizeof buf - 1, f);
        fclose(f);
    }
    buf[used] = 0;
    /* Walked by length, not as a C string. The 1996 file can begin with NUL
     * padding - this release's own DAYTONA.INI starts with 431 of them, because
     * the game writes its settings into a preallocated record - and a string
     * walk would read that first NUL as end of file, then rebuild the file from
     * nothing and drop [Input] and [Screen] on the floor. */
    for (size_t pos = 0; pos < used;) {
        char *p = buf + pos;
        char *nl = memchr(p, '\n', used - pos);
        size_t len = nl ? (size_t)(nl - p) + 1 : used - pos;
        if (!strncasecmp(p, "[Config]", 8))
            have_section = 1;
        if (on && !strncasecmp(p, "Command", 7) && memchr(p, '=', len)) {
            o += (size_t)snprintf(out + o, sizeof out - o, "Command=%s\r\n", value);
            replaced = 1;
        } else if (!on && !strncasecmp(p, "Command", 7) && memchr(p, '=', len)) {
            replaced = 1;                       /* off: drop the line */
        } else if (o + len < sizeof out) {
            memcpy(out + o, p, len);
            o += len;
        }
        pos += len;
    }
    if (on && !replaced) {
        if (!have_section)
            o += (size_t)snprintf(out + o, sizeof out - o, "\r\n[Config]\r\n");
        o += (size_t)snprintf(out + o, sizeof out - o, "Command=%s\r\n", value);
    }
    /* The whole file was just rebuilt from what was read, so the overlay's copy
     * does not need the original kept for it. */
    ini_write_path(path, sizeof path);
    f = fopen(path, "w");
    if (f) {
        fwrite(out, 1, o, f);
        fclose(f);
    }
}

/* ---- the game's window ------------------------------------------------- */

static void game_command(int id)
{
    /* Post to the main game window, not to focus: after startup focus can rest
     * on a hidden dialog (class #32770) whose proc drops game commands. */
    uint32_t hwnd = hle_main_window();
    if (hwnd)
        hle_post_message(hwnd, WM_COMMAND, (uint32_t)id, 0);
}

/* ---- the menu tree ----------------------------------------------------- */

enum { MAX_ROWS = 32 };

static hle_menu_item_t sub_scale[8], sub_clip[3], sub_bg[3], sub_sprite[3];
static hle_menu_item_t sub_motion[2], sub_bars[2], sub_dev[3], sub_winsize[4];
static hle_menu_item_t sub_vol[11], sub_music[11];
static hle_menu_item_t sub_keys[11], prompt_rows[2];
static hle_menu_item_t rows[MAX_ROWS];
#if defined(__ANDROID__) || defined(DAYTONA_IOS)
static hle_menu_item_t sub_touch[3], sub_steer[2];
#define MAX_PICK_ROWS 64
static hle_menu_item_t pick_rows[MAX_PICK_ROWS];
static int pick_count;
static char pick_label_letters[26][2], pick_label_digits[10][2], pick_label_fkeys[12][4];
static const char *const k_touch_names[3] = { "Auto", "On", "Off" };
static const char *const k_steer_names[2] = { "D-Pad", "Joystick" };
#endif

static char label_scale[64], label_clip[40], label_bg[40], label_sprite[40];
static char label_motion[40], label_vol[40], label_music[40], label_winsize[64], label_dev[64];
#if defined(__ANDROID__) || defined(DAYTONA_IOS)
static char label_touch[64], label_steer[64];
#endif
static char label_vol_item[11][16], label_music_item[11][16];

/* ---- key bindings ----------------------------------------------------------
 * The per-frame poller at 0x445B50 walks ten uint16 VK codes at 0xC58430..0xC58442
 * (LEFT, RIGHT, UP, DOWN, ACCEL, BREAK, V1, V2, V3, V4), calls GetAsyncKeyState
 * on each and writes byte [0x4C4600 + VK] before building the control bitmask.
 * It read the ten from DAYTONA.INI [Input] at startup (0x439E80); names and
 * defaults below are the string table at 0x48AC38 and the table at 0x490670.
 * DAYTONA.INI is only rewritten by the game on exit, and that writer does not
 * touch these ten keys, so writing them here survives both restart and exit. */
static const char *const k_key_ini[10] = {
    "LEFT", "RIGHT", "UP", "DOWN", "ACCEL", "BREAK", "V1", "V2", "V3", "V4"
};
static const char *const k_key_label[10] = {
    "Left", "Right", "Up", "Down", "Accelerate", "Brake", "View 1", "View 2", "View 3", "View 4"
};
static const uint16_t k_key_default[10] = { 37, 39, 38, 40, 88, 90, 116, 117, 118, 119 };
static uint16_t g_key_vk[10];
static char label_key_item[10][64], prompt_label[160];
static int g_capture_idx = -1;

static void vk_name(int vk, char *out, size_t n)
{
    vk &= 0xFF;
    switch (vk) {
    case 0:     snprintf(out, n, "None"); return;
    case 0x08:  snprintf(out, n, "Backspace"); return;
    case 0x09:  snprintf(out, n, "Tab"); return;
    case 0x0D:  snprintf(out, n, "Enter"); return;
    case 0x10:  snprintf(out, n, "Shift"); return;
    case 0x11:  snprintf(out, n, "Ctrl"); return;
    case 0x12:  snprintf(out, n, "Alt"); return;
    case 0x13:  snprintf(out, n, "Pause"); return;
    case 0x14:  snprintf(out, n, "Caps Lock"); return;
    case 0x1B:  snprintf(out, n, "Esc"); return;
    case 0x20:  snprintf(out, n, "Space"); return;
    case 0x21:  snprintf(out, n, "Page Up"); return;
    case 0x22:  snprintf(out, n, "Page Down"); return;
    case 0x23:  snprintf(out, n, "End"); return;
    case 0x24:  snprintf(out, n, "Home"); return;
    case 0x25:  snprintf(out, n, "Left Arrow"); return;
    case 0x26:  snprintf(out, n, "Up Arrow"); return;
    case 0x27:  snprintf(out, n, "Right Arrow"); return;
    case 0x28:  snprintf(out, n, "Down Arrow"); return;
    case 0x2D:  snprintf(out, n, "Insert"); return;
    case 0x2E:  snprintf(out, n, "Delete"); return;
    case 0x6A:  snprintf(out, n, "Numpad *"); return;
    case 0x6B:  snprintf(out, n, "Numpad +"); return;
    case 0x6D:  snprintf(out, n, "Numpad -"); return;
    case 0x6E:  snprintf(out, n, "Numpad ."); return;
    case 0x6F:  snprintf(out, n, "Numpad /"); return;
    default: break;
    }
    if (vk >= 0x70 && vk <= 0x87) snprintf(out, n, "F%d", vk - 0x70 + 1);
    else if (vk >= 0x60 && vk <= 0x69) snprintf(out, n, "Numpad %d", vk - 0x60);
    else if ((vk >= 'A' && vk <= 'Z') || (vk >= '0' && vk <= '9')) snprintf(out, n, "%c", vk);
    else snprintf(out, n, "VK %d", vk);
}

static void set_key_vk(int i, uint16_t vk)
{
    if (i < 0 || i >= 10)
        return;
    uint16_t old = MEM16(0xC58430 + 2 * i);
    MEM16(0xC58430 + 2 * i) = vk;
    /* Drop cached and physical state on both codes so a key held across the
     * rebind cannot stay down for a poll interval. */
    MEM8(0x4C4600 + (old & 0xFF)) = 0;
    MEM8(0x4C4600 + (vk & 0xFF)) = 0;
    hle_input_key_state(old & 0xFF, 0);
    hle_input_key_state(vk & 0xFF, 0);
    daytona_input_set_action_vk(i, vk);     /* keep gamepad/touch on the new VK */
    g_key_vk[i] = vk;

    char val[16];
    snprintf(val, sizeof val, "%u", (unsigned)vk);
    hle_ini_set_string("DAYTONA.INI", "Input", k_key_ini[i], val);
}

static void reset_keys(void)
{
    for (int i = 0; i < 10; i++)
        set_key_vk(i, k_key_default[i]);
}

static hle_menu_item_t row(const char *label, const char *hint, int id, int checked)
{
    hle_menu_item_t it;
    memset(&it, 0, sizeof it);
    it.label = label, it.hint = hint, it.id = id, it.checked = checked;
    return it;
}

static hle_menu_item_t group(const char *label, hle_menu_item_t *sub, int n)
{
    hle_menu_item_t it;
    memset(&it, 0, sizeof it);
    it.label = label, it.sub = sub, it.nsub = n;
    return it;
}

static hle_menu_item_t rule(void)
{
    hle_menu_item_t it;
    memset(&it, 0, sizeof it);
    return it;                                  /* label == NULL: a separator */
}

#if defined(__ANDROID__) || defined(DAYTONA_IOS)
/* Keys offered by "Choose Key from List" between a rebind row and the next
 * menu open: the touch screen has no keyboard, so tapping one of these rows
 * sends ID_VK_BASE + VK through chosen(), the same path a captured key takes. */
static void build_pick_rows(void)
{
    static const struct { const char *label; int vk; } named[] = {
        { "Left Arrow", 0x25 }, { "Up Arrow", 0x26 },
        { "Right Arrow", 0x27 }, { "Down Arrow", 0x28 },
        { "Space", 0x20 }, { "Enter", 0x0D }, { "Tab", 0x09 },
        { "Backspace", 0x08 }, { "Delete", 0x2E }, { "Insert", 0x2D },
        { "Shift", 0x10 }, { "Ctrl", 0x11 },
    };
    int n = 0;
    pick_rows[n++] = row("None", NULL, ID_VK_BASE, 0);
    for (size_t i = 0; i < sizeof named / sizeof named[0]; i++)
        pick_rows[n++] = row(named[i].label, NULL, ID_VK_BASE + named[i].vk, 0);
    for (int i = 0; i < 26; i++) {
        pick_label_letters[i][0] = (char)('A' + i);
        pick_label_letters[i][1] = 0;
        pick_rows[n++] = row(pick_label_letters[i], NULL, ID_VK_BASE + 'A' + i, 0);
    }
    for (int i = 0; i < 10; i++) {
        pick_label_digits[i][0] = (char)('0' + i);
        pick_label_digits[i][1] = 0;
        pick_rows[n++] = row(pick_label_digits[i], NULL, ID_VK_BASE + '0' + i, 0);
    }
    for (int i = 0; i < 12; i++) {
        snprintf(pick_label_fkeys[i], sizeof pick_label_fkeys[i], "F%d", i + 1);
        pick_rows[n++] = row(pick_label_fkeys[i], NULL, ID_VK_BASE + 0x70 + i, 0);
    }
    pick_count = n;
}
#endif

/* Every label is rebuilt on open because most of them carry the value they
 * set: a menu that says "Scaling: sharp" is a settings screen, one that says
 * "Scaling" is a list of verbs. */
static int build(void)
{
    snprintf(label_scale, sizeof label_scale, "Scaling: %s", k_scales[g_scale]);
    snprintf(label_clip, sizeof label_clip, "Clip Size: %s",
             g_clip == 0 ? "Normal" : g_clip == 1 ? "Wide" : "Vast");
    snprintf(label_bg, sizeof label_bg, "Background: %s",
             g_bg == 0 ? "High" : g_bg == 1 ? "Low" : "None");
    snprintf(label_sprite, sizeof label_sprite, "Sprites: %s",
             g_sprite == 0 ? "High" : g_sprite == 1 ? "Mid" : "Low");
    snprintf(label_motion, sizeof label_motion, "Motion: %s", g_motion ? "Smooth" : "Fast");
    snprintf(label_vol, sizeof label_vol, "Effects Volume: %d%%", g_vol * 10);
    snprintf(label_music, sizeof label_music, "Music Volume: %d%%", g_music * 10);
    if (g_winsize >= 0 && g_winsize < 4)
        snprintf(label_winsize, sizeof label_winsize, "Window Size: %s", k_win_names[g_winsize]);
    else
        snprintf(label_winsize, sizeof label_winsize, "Window Size");
    if (g_device >= 0 && g_device < 3)
        snprintf(label_dev, sizeof label_dev, "Control Device: %s", k_dev_names[g_device]);
    else
        snprintf(label_dev, sizeof label_dev, "Control Device");
#if defined(__ANDROID__) || defined(DAYTONA_IOS)
    snprintf(label_touch, sizeof label_touch, "Touch Controls: %s", k_touch_names[g_touch_mode]);
    snprintf(label_steer, sizeof label_steer, "Touch Steering: %s",
             k_steer_names[g_touch_steer == DAYTONA_TOUCH_STEER_STICK ? 1 : 0]);
#endif

    for (int i = 0; i < N_SCALES; i++)
        sub_scale[i] = row(k_scales[i], NULL, ID_SCALE_0 + i, i == g_scale);
    for (int i = 0; i < 4; i++)
        sub_winsize[i] = row(k_win_names[i], NULL, ID_WINSIZE_0 + i, i == g_winsize);
    static const char *clip[] = { "Normal", "Wide", "Vast" };
    static const char *det[] = { "High", "Low", "None" };
    static const char *spr[] = { "High", "Mid", "Low" };
    for (int i = 0; i < 3; i++) {
        sub_clip[i] = row(clip[i], NULL, ID_CLIP_NORMAL + i, i == g_clip);
        sub_bg[i] = row(det[i], NULL, ID_BG_HIGH + i, i == g_bg);
        sub_sprite[i] = row(spr[i], NULL, ID_SPRITE_HIGH + i, i == g_sprite);
        sub_dev[i] = row(k_dev_names[i], NULL, ID_DEV_KEYBOARD + i, i == g_device);
    }
    sub_motion[0] = row("Fast", NULL, ID_MOTION_FAST, g_motion == 0);
    sub_motion[1] = row("Smooth", NULL, ID_MOTION_SMOOTH, g_motion == 1);
    sub_bars[0] = row("Black", NULL, ID_BARS_BLACK, g_bars == 0);
    sub_bars[1] = row("Blurred", NULL, ID_BARS_BLUR, g_bars == 1);
    for (int i = 0; i <= 10; i++) {
        snprintf(label_vol_item[i], sizeof label_vol_item[i], "%d%%", i * 10);
        snprintf(label_music_item[i], sizeof label_music_item[i], "%d%%", i * 10);
        sub_vol[i] = row(label_vol_item[i], NULL, ID_VOL_0 + i, i == g_vol);
        sub_music[i] = row(label_music_item[i], NULL, ID_MUSIC_0 + i, i == g_music);
    }
#if defined(__ANDROID__) || defined(DAYTONA_IOS)
    for (int i = 0; i < 3; i++)
        sub_touch[i] = row(k_touch_names[i], NULL, ID_TOUCH_AUTO + i, i == g_touch_mode);
    for (int i = 0; i < 2; i++)
        sub_steer[i] = row(k_steer_names[i], NULL, ID_TOUCH_STEER_DPAD + i,
                           i == (g_touch_steer == DAYTONA_TOUCH_STEER_STICK ? 1 : 0));
#endif

    int n = 0;
    rows[n++] = row("Fullscreen", "F11", ID_FULLSCREEN, g_fs);
    rows[n++] = group(label_scale, sub_scale, N_SCALES);
    rows[n++] = group(g_bars ? "Bars: blurred" : "Bars: black", sub_bars, 2);
#if !defined(__ANDROID__) && !defined(DAYTONA_IOS)
    rows[n++] = group(label_winsize, sub_winsize, 4);
#endif
    rows[n++] = rule();
    rows[n++] = group(label_clip, sub_clip, 3);
    rows[n++] = group(label_bg, sub_bg, 3);
    rows[n++] = group(label_sprite, sub_sprite, 3);
    rows[n++] = group(label_motion, sub_motion, 2);
    rows[n++] = row("Background Display", NULL, ID_BGDISP, g_bgdisp);
    rows[n++] = row("See-Through", NULL, ID_SEETHROUGH, g_seethru);
    rows[n++] = rule();
    rows[n++] = group(label_vol, sub_vol, 11);
    rows[n++] = group(label_music, sub_music, 11);
    rows[n++] = rule();
    rows[n++] = group(label_dev, sub_dev, 3);
#if defined(__ANDROID__) || defined(DAYTONA_IOS)
    rows[n++] = group(label_touch, sub_touch, 3);
    rows[n++] = group(label_steer, sub_steer, 2);
#if defined(__ANDROID__)
    rows[n++] = row("Edit Touch Layout", NULL, ID_TOUCH_LAYOUT, 0);
#endif
#endif
    rows[n++] = rule();
    rows[n++] = row("Unlock All Cars", NULL, ID_UNLOCK, g_unlock);
    /* Kept after Unlock All Cars (row 14 of the selectable items). */
    for (int i = 0; i < 10; i++) {
        char kn[32];
        vk_name(g_key_vk[i], kn, sizeof kn);
        snprintf(label_key_item[i], sizeof label_key_item[i], "%s: %s", k_key_label[i], kn);
        sub_keys[i] = row(label_key_item[i], NULL, ID_KEY_0 + i, 0);
    }
    sub_keys[10] = row("Reset to Defaults", NULL, ID_KEY_RESET, 0);
    rows[n++] = group("Key Bindings", sub_keys, 11);
    rows[n++] = row("Restart Race", "Alt+R", ID_RESTART, 0);
    rows[n++] = row("Exit", "Alt+F4", ID_EXIT, 0);
    return n;
}

/* ---- actions ----------------------------------------------------------- */

static void store_volume(void)
{
    hle_dsound_set_master(g_vol / 10.0f);
    daytona_mci_set_gain(g_music / 10.0f);
    cfg_set("effects_volume", g_vol);
    cfg_set("music_volume", g_music);
}

static void set_unlock(int on)
{
    g_unlock = on;
    ini_set_command("UMAUMA", on);
    /* The game turns [Config] Command into car flags at every race start
     * (0x44A400). Writing the value now makes the running session behave the
     * same way instead of waiting for the next launch. */
    MEM32(0x48AC04) = on ? 3u : 0u;
    cfg_set("unlock_all_cars", on);
}

static void apply_window_size(int i)
{
    if (i < 0 || i > 3) i = 1;
    hle_screen_window_size(k_win_w[i], k_win_h[i]);
}

static void chosen(int id)
{
    if (id >= ID_SCALE_0 && id < ID_SCALE_0 + N_SCALES) {
        g_scale = id - ID_SCALE_0;
        hle_screen_scale(k_scales[g_scale]);
        cfg_set("scaling", g_scale);
    } else if (id >= ID_WINSIZE_0 && id <= ID_WINSIZE_N) {
        g_winsize = id - ID_WINSIZE_0;
        apply_window_size(g_winsize);
        cfg_set("window_size", g_winsize);
        if (g_winsize < 3) {
            /* 1x/2x/3x presets are exact multiples of 640x480: integer scale. */
            hle_screen_scale("integer");
            for (int i = 0; i < N_SCALES; i++)
                if (strcmp(k_scales[i], "integer") == 0) { g_scale = i; break; }
            cfg_set("scaling", g_scale);
        }
    } else if (id == ID_FULLSCREEN) {
        g_fs = !g_fs;
        hle_screen_fullscreen(g_fs);
        cfg_set("fullscreen", g_fs);
    } else if (id == ID_BARS_BLACK || id == ID_BARS_BLUR) {
        g_bars = id == ID_BARS_BLUR;
        hle_screen_bars(g_bars);
        cfg_set("bars", g_bars);
    } else if (id >= ID_CLIP_NORMAL && id <= ID_CLIP_VAST) {
        g_clip = id - ID_CLIP_NORMAL;
        game_command(CMD_CLIP_NORMAL + g_clip);
    } else if (id >= ID_BG_HIGH && id <= ID_BG_NONE) {
        g_bg = id - ID_BG_HIGH;
        game_command(CMD_BG_HIGH + (g_bg == 0 ? 0 : g_bg == 1 ? 2 : 5));
    } else if (id >= ID_SPRITE_HIGH && id <= ID_SPRITE_LOW) {
        g_sprite = id - ID_SPRITE_HIGH;
        game_command(CMD_SPRITE_HIGH + g_sprite);
    } else if (id == ID_MOTION_FAST || id == ID_MOTION_SMOOTH) {
        g_motion = id == ID_MOTION_SMOOTH;
        game_command(g_motion ? CMD_MOTION_SMOOTH : CMD_MOTION_FAST);
    } else if (id == ID_BGDISP) {
        g_bgdisp = !g_bgdisp;
        game_command(CMD_BG_DISP);
    } else if (id == ID_SEETHROUGH) {
        g_seethru = !g_seethru;
        game_command(CMD_SEETHROUGH);
    } else if (id >= ID_VOL_0 && id <= ID_VOL_0 + 10) {
        g_vol = id - ID_VOL_0;
        store_volume();
    } else if (id >= ID_MUSIC_0 && id <= ID_MUSIC_0 + 10) {
        g_music = id - ID_MUSIC_0;
        store_volume();
    } else if (id >= ID_DEV_KEYBOARD && id <= ID_DEV_HANDLE) {
        g_device = id - ID_DEV_KEYBOARD;
        game_command(g_device == 0 ? CMD_DEV_KEYBOARD : g_device == 1 ? CMD_DEV_PAD : CMD_DEV_HANDLE);
    } else if (id == ID_UNLOCK) {
        set_unlock(!g_unlock);
    } else if (id >= ID_TOUCH_AUTO && id <= ID_TOUCH_OFF) {
        g_touch_mode = id - ID_TOUCH_AUTO;
        daytona_touch_set_mode(g_touch_mode);
    } else if (id == ID_TOUCH_STEER_DPAD || id == ID_TOUCH_STEER_STICK) {
        g_touch_steer = id == ID_TOUCH_STEER_STICK ? DAYTONA_TOUCH_STEER_STICK : DAYTONA_TOUCH_STEER_DPAD;
        daytona_touch_set_steer(g_touch_steer);
    } else if (id == ID_TOUCH_LAYOUT) {
        daytona_touch_open_editor();
    } else if (id >= ID_KEY_0 && id < ID_KEY_0 + 10) {
        g_capture_idx = id - ID_KEY_0;
        snprintf(prompt_label, sizeof prompt_label, "Press a key for %s (Esc cancels)", k_key_label[g_capture_idx]);
        prompt_rows[0] = row(prompt_label, NULL, ID_KEY_PROMPT, 0);
#if defined(__ANDROID__) || defined(DAYTONA_IOS)
        prompt_rows[1] = group("Choose Key from List", pick_rows, pick_count);
        hle_screen_menu(prompt_rows, 2, chosen);
#else
        hle_screen_menu(prompt_rows, 1, chosen);
#endif
    } else if (id == ID_KEY_PROMPT) {
        g_capture_idx = -1;               /* clicked the prompt: cancel */
    } else if (id >= ID_VK_BASE && id < ID_VK_BASE + 256) {
        /* A touch key-picker row chosen instead of a physical key. */
        if (g_capture_idx >= 0) {
            set_key_vk(g_capture_idx, (uint16_t)(id - ID_VK_BASE));
            g_capture_idx = -1;
            hle_screen_menu(rows, build(), chosen);
        }
    } else if (id == ID_KEY_RESET) {
        reset_keys();
        hle_screen_menu(rows, build(), chosen);
    } else if (id == ID_RESTART) {
        game_command(CMD_RESTART);
    } else if (id == ID_EXIT) {
        if (hle_first_hwnd())
            game_command(CMD_EXIT);
        else
            hle_exit(0);
    }
}

/* Offered before menu navigation (hle_screen_capture_hook). While a rebind is
 * armed every key press and release is ours: Esc cancels back to the main menu,
 * any other mapped key is written to 0xC58430 and DAYTONA.INI and brings the
 * main menu back so the new label is visible immediately. */
static int capture_key(int scancode, int down)
{
    if (g_capture_idx < 0)
        return 0;
    if (!hle_screen_menu_open()) {        /* prompt dismissed by a click outside */
        g_capture_idx = -1;
        return 0;
    }
    if (down) {
        if (scancode == SC_ESC) {
            g_capture_idx = -1;
            hle_screen_menu(rows, build(), chosen);
            return 1;
        }
        int vk = hle_scancode_to_vk(scancode);
        if (!vk)
            return 1;                     /* key with no VK: keep waiting */
        set_key_vk(g_capture_idx, (uint16_t)vk);
        g_capture_idx = -1;
        hle_screen_menu(rows, build(), chosen);
    }
    return 1;                             /* neither press nor release reaches the game */
}

/* ---- opening ----------------------------------------------------------- */

/* The game reads DAYTONA.INI once at startup (0x439E80) into its globals, then
 * updates those globals on its own menu commands (0x438DD0) and hotkeys, and
 * writes DAYTONA.INI back only at shutdown (0x437E50). So re-reading the INI
 * file on open would show stale values after an in-game change; reading the
 * globals shows the live state, which started from the INI. The addresses and
 * encodings below are from the WM_COMMAND handler and the INI reader/writer:
 *   ClipLevel 0x48AC30: 0/1/2 = Normal/Wide/Vast (462/463/464 subtract 0x1CE)
 *   Device   0x48ABB0:  KEYBOARD=8, PC_ANALOG=4, PC_HANDLE=0x20 (111/113/123)
 *   BG level 0x48AC28:  High=3, Low=1, None=0 (452/454/457 pass these)
 *   Sprites  0x48AC2C:  High=0, Mid=1, Low=2 (458/459/460 pass these)
 *   Motion   0x481D80:  Fast=2 (465), Smooth=3 (466)
 *   BG disp  0x48ABD4:  command 467 ticks the item when this reads back 0
 *   SeeThru  0x48AC08:  command 468 ticks the item from its new value
 */
static void sync_from_game(void)
{
    int clip = (int)MEM32(0x48AC30);
    if (clip >= 0 && clip <= 2) g_clip = clip;

    switch (MEM16(0x48ABB0)) {
    case 8:    g_device = 0; break;
    case 4:    g_device = 1; break;
    case 0x20: g_device = 2; break;
    default:   g_device = -1; break;      /* SEGA_DIGITAL/ANALOG: no matching row */
    }

    switch (MEM32(0x48AC28)) {
    case 3: g_bg = 0; break;
    case 1: g_bg = 1; break;
    case 0: g_bg = 2; break;
    }

    int spr = (int)MEM32(0x48AC2C);
    if (spr >= 0 && spr <= 2) g_sprite = spr;

    int mot = (int)MEM32(0x481D80);
    if (mot == 2) g_motion = 0;
    else if (mot == 3) g_motion = 1;

    g_bgdisp = MEM32(0x48ABD4) == 0;
    g_seethru = MEM32(0x48AC08) != 0;
    g_unlock = ini_command_is("UMAUMA");
    for (int i = 0; i < 10; i++)
        g_key_vk[i] = (uint16_t)(MEM16(0xC58430 + 2 * i) & 0xFF);

    const char *sc = hle_screen_settings(&g_bars, &g_fs);
    if (sc) {
        for (int i = 0; i < N_SCALES; i++)
            if (strcmp(sc, k_scales[i]) == 0) { g_scale = i; break; }
    }

#if !defined(__ANDROID__) && !defined(DAYTONA_IOS)
    int ww = 0, wh = 0, dw = 0, dh = 0;
    hle_screen_window_size_get(&ww, &wh);
    g_winsize = -1;                       /* -1: manually sized, none ticked */
    for (int i = 0; i < 3; i++)
        if (ww == k_win_w[i] && wh == k_win_h[i]) { g_winsize = i; break; }
    if (g_winsize < 0 && hle_screen_desktop(&dw, &dh) && ww == dw && wh == dh)
        g_winsize = 3;
#endif
}

static void open_menu(void)
{
    if (hle_screen_menu_open())
        return;
    sync_from_game();
    hle_screen_menu(rows, build(), chosen);
}

/* ---- the key that opens it --------------------------------------------- */

static int alt_down, alt_used;

static int key_hook(int scancode, int down)
{
    if (scancode == SC_LALT || scancode == SC_RALT) {
        if (down) {
            alt_down = 1, alt_used = 0;
        } else {
            if (alt_down && !alt_used)
                open_menu();          /* Alt alone, as Windows opened a menu bar */
            alt_down = 0;
        }
        return 0;                     /* the game still sees Alt, as it did on Windows */
    }
    if (alt_down)
        alt_used = 1;                 /* Alt+key is a command, not a tap */
    if (scancode == SC_F10 && down) {
        /* Toggle from any caller: SDL keys, gamepad Back/long Start and touch
         * MENU all reach here (the latter two call the hook directly). */
        if (hle_screen_menu_open()) hle_screen_menu_close();
        else open_menu();
        return 1;
    }
    return 0;
}

void daytona_menu_install(void)
{
    g_fs = cfg_get("fullscreen", 1);
    g_scale = cfg_get("scaling", 0);
    g_bars = cfg_get("bars", 0);
    g_winsize = cfg_get("window_size", 1);
    g_vol = cfg_get("effects_volume", 8);
    g_music = cfg_get("music_volume", 8);
    g_unlock = ini_command_is("UMAUMA");
    if (g_unlock)
        MEM32(0x48AC04) = 3u;

    /* Installed before the guest runs, so its globals do not yet hold what
     * DAYTONA.INI says. Seed the two INI-backed rows from the file itself
     * (through win32hle's overlay-aware, NUL-safe profile reader); every open
     * afterwards syncs from the live globals. */
    int clip_ini = hle_ini_get_int("DAYTONA.INI", "Screen", "ClipLevel", -1);
    if (clip_ini >= 0 && clip_ini <= 2) g_clip = clip_ini;
    char devbuf[64];
    if (hle_ini_get_string("DAYTONA.INI", "Input", "Device", devbuf, sizeof devbuf)) {
        if (!strcasecmp(devbuf, "KEYBOARD")) g_device = 0;
        else if (!strcasecmp(devbuf, "PC_ANALOG")) g_device = 1;
        else if (!strcasecmp(devbuf, "PC_HANDLE")) g_device = 2;
        else g_device = -1;
    }
    for (int i = 0; i < 10; i++)
        g_key_vk[i] = (uint16_t)(hle_ini_get_int("DAYTONA.INI", "Input", k_key_ini[i], k_key_default[i]) & 0xFF);

    if (g_scale < 0 || g_scale >= N_SCALES)
        g_scale = 0;
    if (g_winsize < 0 || g_winsize > 3)
        g_winsize = 1;
    if (g_vol < 0 || g_vol > 10)
        g_vol = 8;
    if (g_music < 0 || g_music > 10)
        g_music = 8;

    store_volume();
    hle_screen_bars(g_bars);
    hle_screen_scale(k_scales[g_scale]);
    apply_window_size(g_winsize);
    hle_screen_settings(&g_bars, &g_fs);   /* g_fs as the window actually opened */
    hle_screen_key_hook = key_hook;
    hle_screen_capture_hook = capture_key;
#if defined(__ANDROID__) || defined(DAYTONA_IOS)
    build_pick_rows();
    g_touch_mode = daytona_touch_mode_query();
    if (g_touch_mode < DAYTONA_TOUCH_AUTO || g_touch_mode > DAYTONA_TOUCH_OFF)
        g_touch_mode = DAYTONA_TOUCH_AUTO;
    daytona_touch_set_mode(g_touch_mode);
    g_touch_steer = daytona_touch_steer_query();
    if (g_touch_steer < DAYTONA_TOUCH_STEER_DPAD || g_touch_steer > DAYTONA_TOUCH_STEER_STICK)
        g_touch_steer = DAYTONA_TOUCH_STEER_DPAD;
    daytona_touch_set_steer(g_touch_steer);
    daytona_native_menu_install();
#endif
}
