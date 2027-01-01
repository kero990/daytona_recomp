/*
 * Simplified Chinese strings for the native mobile menu drawer.
 *
 * game_menu.c keeps its English labels untouched (they double as scaling mode
 * names, key-map labels and test anchors).  Only the native menu bridge calls
 * this table, and only when the device's system language is Chinese.
 */
#include <stdio.h>
#include <string.h>

#include "menu_i18n.h"

typedef struct { const char *en; const char *zh; } pair_t;

static const char *lookup(const pair_t *tab, size_t count, const char *key, size_t klen)
{
    if (!klen)
        return NULL;
    for (size_t i = 0; i < count; i++) {
        if (strlen(tab[i].en) == klen && memcmp(tab[i].en, key, klen) == 0)
            return tab[i].zh;
    }
    return NULL;
}

static const char *action_zh(const char *key, size_t klen)
{
    static const pair_t tab[] = {
        { "Left", "左转" }, { "Right", "右转" },
        { "Up", "向上" }, { "Down", "向下" },
        { "Accelerate", "加速（油门）" }, { "Brake", "刹车" },
        { "View 1", "视角 1" }, { "View 2", "视角 2" },
        { "View 3", "视角 3" }, { "View 4", "视角 4" },
    };
    return lookup(tab, sizeof tab / sizeof tab[0], key, klen);
}

static const char *value_zh(const char *val, size_t vlen)
{
    static const pair_t tab[] = {
        { "sharp", "清晰" }, { "smooth", "平滑" }, { "crt", "CRT 扫描线" },
        { "nearest", "最近邻" }, { "integer", "整数缩放" },
        { "Normal", "标准" }, { "Wide", "宽" }, { "Vast", "超宽" },
        { "High", "高" }, { "Mid", "中" }, { "Low", "低" }, { "None", "无" },
        { "Fast", "快速" }, { "Smooth", "平滑" },
        { "Black", "纯黑" }, { "Blurred", "模糊" },
        { "black", "纯黑" }, { "blurred", "模糊" },
        { "Keyboard", "键盘" }, { "PC Pad", "手柄（PC Pad）" },
        { "PC Handle", "方向盘（PC Handle）" },
        { "Fit to desktop", "适应桌面" },
        { "Auto", "自动" }, { "On", "开启" }, { "Off", "关闭" },
        { "D-Pad", "方向键" }, { "Joystick", "摇杆" },
        /* Key names used as values of Key Bindings rows. */
        { "Left Arrow", "左方向键" }, { "Right Arrow", "右方向键" },
        { "Up Arrow", "上方向键" }, { "Down Arrow", "下方向键" },
        { "Space", "空格" }, { "Enter", "回车" }, { "Esc", "Esc" },
        { "Shift", "Shift" }, { "Ctrl", "Ctrl" }, { "Alt", "Alt" },
        { "Backspace", "退格" }, { "Tab", "Tab" }, { "Caps Lock", "大写锁定" },
        { "Page Up", "Page Up" }, { "Page Down", "Page Down" },
        { "Home", "Home" }, { "End", "End" }, { "Insert", "Insert" },
        { "Delete", "Delete" },
    };
    return lookup(tab, sizeof tab / sizeof tab[0], val, vlen);
}

static void append_part(char *out, size_t n, size_t *pos, const char *s, size_t len)
{
    if (!n)
        return;
    for (size_t i = 0; i < len; i++) {
        if (*pos + 1 >= n)
            break;
        out[(*pos)++] = s[i];
    }
    out[*pos] = 0;
}

static void append_str(char *out, size_t n, size_t *pos, const char *s)
{
    append_part(out, n, pos, s, strlen(s));
}

int daytona_menu_label_zh(const char *label, char *out, size_t n)
{
    static const pair_t exact[] = {
        { "Fullscreen", "全屏显示" },
        { "Background Display", "背景显示" },
        { "See-Through", "透视效果" },
        { "Unlock All Cars", "解锁隐藏车辆" },
        { "Key Bindings", "键位设置" },
        { "Reset to Defaults", "恢复默认键位" },
        { "Edit Touch Layout", "编辑触屏按键布局" },
        { "Choose Key from List", "从列表选择按键" },
        { "Restart Race", "重新开始比赛" },
        { "Exit", "退出游戏" },
        /* Standalone key names in the touch key picker. */
        { "None", "无" },
        { "Left Arrow", "左方向键" }, { "Right Arrow", "右方向键" },
        { "Up Arrow", "上方向键" }, { "Down Arrow", "下方向键" },
        { "Space", "空格" }, { "Enter", "回车" },
        { "Backspace", "退格" }, { "Tab", "Tab" },
        { "Shift", "Shift" }, { "Ctrl", "Ctrl" },
        { "Insert", "Insert" }, { "Delete", "Delete" },
    };
    static const pair_t prefixes[] = {
        { "Scaling", "画面缩放" },
        { "Clip Size", "远景距离" },
        { "Background", "背景精细度" },
        { "Sprites", "景物精细度" },
        { "Motion", "运动模式" },
        { "Effects Volume", "音效音量" },
        { "Music Volume", "音乐音量" },
        { "Window Size", "窗口尺寸" },
        { "Control Device", "控制设备" },
        { "Touch Controls", "触屏按键" },
        { "Touch Steering", "触屏转向" },
        { "Bars", "黑边样式" },
    };

    if (!out || !n)
        return 0;
    out[0] = 0;
    if (!label) {
        return 0;
    }

    const char *zh = lookup(exact, sizeof exact / sizeof exact[0], label, strlen(label));
    if (zh) {
        snprintf(out, n, "%s", zh);
        return 1;
    }

    const char *colon = strstr(label, ": ");
    if (colon) {
        size_t plen = (size_t)(colon - label);
        const char *val = colon + 2;
        size_t vlen = strlen(val);
        const char *zh_pre = lookup(prefixes, sizeof prefixes / sizeof prefixes[0], label, plen);
        const char *zh_act = zh_pre ? NULL : action_zh(label, plen);
        size_t pos = 0;
        if (zh_pre) {
            append_str(out, n, &pos, zh_pre);
            append_str(out, n, &pos, "：");
            const char *zh_val = value_zh(val, vlen);
            append_str(out, n, &pos, zh_val ? zh_val : val);
            return 1;
        }
        if (zh_act) {
            append_str(out, n, &pos, zh_act);
            append_str(out, n, &pos, "：");
            const char *zh_val = value_zh(val, vlen);
            append_str(out, n, &pos, zh_val ? zh_val : val);
            return 1;
        }
    }

    snprintf(out, n, "%s", label);
    return 0;
}

int daytona_menu_prompt_zh(const char *label, char *out, size_t n)
{
    static const char k_head[] = "Press a key for ";
    static const char k_tail[] = " (Esc cancels)";
    size_t l, h = strlen(k_head), t = strlen(k_tail);

    if (!out || !n)
        return 0;
    out[0] = 0;
    if (!label)
        return 0;
    l = strlen(label);
    if (l > h + t && strncmp(label, k_head, h) == 0 &&
        strcmp(label + l - t, k_tail) == 0) {
        size_t alen = l - h - t;
        const char *act = action_zh(label + h, alen);
        if (act) {
            snprintf(out, n, "请按下新按键：%s（Esc 取消）", act);
            return 1;
        }
        snprintf(out, n, "请按下新按键（Esc 取消）");
        return 1;
    }
    return daytona_menu_label_zh(label, out, n);
}
