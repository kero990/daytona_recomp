/*
 * Ported from RetroWave64/re3-recomp (MIT), android/app/src/main/java/com/re3thor/game/TouchPad.java.
 * Adapted to Daytona's DAYTONA_ACT_* action bits (src/touch_pad.c) and made
 * self-contained (no dependency on the host activity's preference helper).
 */
package com.daytona.recomp;

import android.content.Context;
import android.content.SharedPreferences;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.os.SystemClock;
import android.util.Log;
import android.util.SparseArray;
import android.util.SparseLongArray;
import android.view.InputDevice;
import android.view.MotionEvent;
import android.view.View;

/**
 * On-screen touch controls over the game, for devices without a controller:
 * a left/right D-pad (or the old eight-way stick, see STEERING below) and
 * buttons that hold the same actions a controller would (src/touch_pad.c feeds
 * DAYTONA_SRC_TOUCH, and the bridge turns them into the virtual keys from
 * DAYTONA.INI [Input]).
 *
 * The MENU button at the top centre opens the native settings drawer (the
 * same F10 the gamepad sends). Layout editing moved into the drawer
 * ("Edit Touch Layout" -> openEditor()): each control can be dragged and
 * resized; the layout is kept in preferences.
 *
 * TOUCH setting (menu: Touch Controls): AUTO shows the controls while no
 * controller is active (a touch brings them back, a controller button hides
 * them), ON always, OFF never. STEERING (menu: Touch Steering): D-PAD (default)
 * draws the steer control as two left/right arrow buttons, since the game's
 * keyboard input only has digital left/right; STICK keeps the eight-way knob.
 */
public final class TouchPad extends View {
    /** Action bits, matching DAYTONA_ACT_* in src/input_bridge.h. */
    public static final int LEFT = 1 << 0, RIGHT = 1 << 1, UP = 1 << 2, DOWN = 1 << 3,
            ACCEL = 1 << 4, BREAK = 1 << 5, V1 = 1 << 6, V2 = 1 << 7, V3 = 1 << 8, V4 = 1 << 9,
            ENTER = 1 << 10;

    /** Display modes, matching DAYTONA_TOUCH_* in src/touch_pad.h. */
    public static final int MODE_AUTO = 0, MODE_ON = 1, MODE_OFF = 2;
    private static final String[] MODE_NAMES = { "auto", "on", "off" };
    public static final String PREF_MODE = "touch";
    /** Steering shapes, matching DAYTONA_TOUCH_STEER_* in src/touch_pad.h. */
    public static final int STEER_DPAD = 0, STEER_STICK = 1;
    public static final String PREF_STEER = "touch_steer";
    private static final String PREFS = "touch", PREFS_SETTINGS = "settings", PREF_LAYOUT = "layout_v3";

    /** How long a combo holds its first bits before it taps the others, and the tap's beat. */
    private static final long COMBO_DELAY_MS = 280, COMBO_TAP_MS = 110;

    private static native void nativeHold(int bits);
    private static native void nativeMenu();

    /** One control: the stick, or a button. Positions are fractions of the view. */
    public static final class Control {
        final String id, label;
        final int bits, tapBits;
        final float x0, y0, size0;
        final boolean stick;
        float x, y, size;

        private Control(String id, String label, int bits, int tapBits, float x, float y, float size, boolean stick) {
            this.id = id; this.label = label; this.bits = bits; this.tapBits = tapBits;
            this.x0 = this.x = x; this.y0 = this.y = y; this.size0 = this.size = size; this.stick = stick;
        }

        public static Control stick(float x, float y, float size) {
            return new Control("stick", "", 0, 0, x, y, size, true);
        }

        public static Control button(String id, String label, int bits, float x, float y, float size) {
            return new Control(id, label, bits, 0, x, y, size, false);
        }

        /** Holds bits, and while held taps tapBits (after COMBO_DELAY_MS). */
        public static Control combo(String id, String label, int bits, int tapBits, float x, float y, float size) {
            return new Control(id, label, bits, tapBits, x, y, size, false);
        }

        float radius(View v) { return size * v.getHeight() / 2f; }
        float cx(View v) { return x * v.getWidth(); }
        float cy(View v) { return y * v.getHeight(); }
    }

    /** Default landscape layout for Daytona: steering on the left, pedals on the
     *  right, the view buttons in a compact row along the top edge, ENTER at
     *  bottom centre (a pad's Start position) and the gear shifter above the
     *  pedals. The shift buttons drive UP/DOWN, the game's gear-change keys
     *  (DAYTONA.INI [Input]), so manual-transmission cars can shift.
     *  The "stick" control is the steer control: drawn as a left/right D-pad
     *  unless Touch Steering is set to Joystick. */
    public static Control[] defaultControls() {
        return new Control[] {
            Control.stick(0.16f, 0.68f, 0.34f),
            Control.button("accel", "GAS", ACCEL, 0.86f, 0.72f, 0.24f),
            Control.button("break", "BRK", BREAK, 0.68f, 0.83f, 0.17f),
            Control.button("enter", "ENTER", ENTER, 0.50f, 0.88f, 0.13f),
            Control.button("shiftup", "SHIFT+", UP, 0.70f, 0.40f, 0.14f),
            Control.button("shiftdn", "SHIFT-", DOWN, 0.70f, 0.59f, 0.14f),
            Control.button("v1", "V1", V1, 0.65f, 0.10f, 0.11f),
            Control.button("v2", "V2", V2, 0.74f, 0.10f, 0.11f),
            Control.button("v3", "V3", V3, 0.83f, 0.10f, 0.11f),
            Control.button("v4", "V4", V4, 0.92f, 0.10f, 0.11f),
        };
    }

    private final Control[] controls;
    private final SharedPreferences prefs;
    private int mode, steerMode;
    /** Top-centre MENU button: opens the native settings drawer. Not editable. */
    private final Control menuBtn = Control.button("menu", "MENU", 0, 0.5f, 0.07f, 0.1f);

    /** Which control each finger holds (pointer id -> control) and where its
     *  last event was (the steer control computes direction from that). */
    private final SparseArray<Control> fingers = new SparseArray<>();
    private final SparseArray<float[]> lastPos = new SparseArray<>();
    private final SparseLongArray since = new SparseLongArray();
    private int stickBits;
    private float knobX, knobY;
    private int sent = -1;
    private boolean shown, editing, linked = true, menuHidden;

    /** The editor: the control being moved or resized, and where the finger took it. */
    private Control picked;
    private float grabX, grabY;
    private final String[] tools = { "SMALLER", "BIGGER", "RESET", "DONE" };
    private final RectF[] toolRects = { new RectF(), new RectF(), new RectF(), new RectF() };

    private final Paint fill = new Paint(Paint.ANTI_ALIAS_FLAG), line = new Paint(Paint.ANTI_ALIAS_FLAG),
            text = new Paint(Paint.ANTI_ALIAS_FLAG);

    private final Runnable tick = this::tick;

    public TouchPad(Context c, Control[] controls) {
        super(c);
        this.controls = controls;
        this.prefs = c.getSharedPreferences(c.getPackageName() + "." + PREFS, Context.MODE_PRIVATE);
        this.mode = modeInt(c);
        this.steerMode = steerInt(c);
        line.setStyle(Paint.Style.STROKE);
        text.setColor(Color.WHITE);
        text.setTextAlign(Paint.Align.CENTER);
        text.setTypeface(Typeface.create(Typeface.DEFAULT, Typeface.BOLD));
        text.setLetterSpacing(0.08f);
        load();
        shown = mode == MODE_ON || (mode == MODE_AUTO && !controllerConnected(c));
        updateVisibility();
    }

    public TouchPad(Context c) { this(c, defaultControls()); }

    /** The TOUCH setting (0=auto 1=on 2=off), persisted as a string in prefs. */
    public static int modeInt(Context c) {
        String m = c.getSharedPreferences(c.getPackageName() + "." + PREFS_SETTINGS, Context.MODE_PRIVATE)
                .getString(PREF_MODE, "auto");
        for (int i = 0; i < MODE_NAMES.length; i++) if (MODE_NAMES[i].equals(m)) return i;
        return MODE_AUTO;
    }

    /** Persist the mode; SDLActivity.setTouchMode applies it to the live view. */
    public static void persistMode(Context c, int mode) {
        if (mode < MODE_AUTO || mode > MODE_OFF) mode = MODE_AUTO;
        c.getSharedPreferences(c.getPackageName() + "." + PREFS_SETTINGS, Context.MODE_PRIVATE)
                .edit().putString(PREF_MODE, MODE_NAMES[mode]).apply();
    }

    /** Called on the UI thread when the settings menu changes the mode. */
    public void applyMode(int m) {
        if (m < MODE_AUTO || m > MODE_OFF) m = MODE_AUTO;
        mode = m;
        if (mode == MODE_OFF) {
            editing = false;
            releaseAll();
            shown = false;
        } else if (mode == MODE_ON) {
            shown = true;
        } else {
            shown = !controllerConnected(getContext());
        }
        updateVisibility();
        invalidate();
    }

    /** The steering shape (0 = D-pad, 1 = eight-way stick), persisted in settings. */
    public static int steerInt(Context c) {
        int s = c.getSharedPreferences(c.getPackageName() + "." + PREFS_SETTINGS, Context.MODE_PRIVATE)
                .getInt(PREF_STEER, STEER_DPAD);
        return s == STEER_STICK ? STEER_STICK : STEER_DPAD;
    }

    /** Persist the steering shape; SDLActivity.setTouchSteer applies it live. */
    public static void persistSteer(Context c, int steer) {
        if (steer != STEER_DPAD && steer != STEER_STICK) steer = STEER_DPAD;
        c.getSharedPreferences(c.getPackageName() + "." + PREFS_SETTINGS, Context.MODE_PRIVATE)
                .edit().putInt(PREF_STEER, steer).apply();
    }

    /** Called on the UI thread when the settings menu changes Touch Steering. */
    public void applySteer(int s) {
        if (s != STEER_DPAD && s != STEER_STICK) s = STEER_DPAD;
        if (steerMode == s) return;
        steerMode = s;
        releaseAll();
        invalidate();
    }

    /** Called on the UI thread while the native drawer covers the game. */
    public void setMenuHidden(boolean hidden) {
        if (menuHidden == hidden) return;
        menuHidden = hidden;
        if (hidden) releaseAll();
        updateVisibility();
        invalidate();
    }

    private void updateVisibility() {
        boolean visible = !menuHidden && (mode != MODE_OFF || editing);
        setVisibility(visible ? VISIBLE : GONE);
    }

    /** Open the layout editor from the settings menu (UI thread). */
    public void openEditor() {
        shown = true;
        menuHidden = false;
        startEditing();
        updateVisibility();
    }

    /** A controller (not the touch screen or a keyboard) is connected. */
    public static boolean controllerConnected(Context c) {
        for (int id : InputDevice.getDeviceIds()) {
            InputDevice d = InputDevice.getDevice(id);
            if (d == null || d.isVirtual()) continue;
            int s = d.getSources();
            if ((s & InputDevice.SOURCE_GAMEPAD) == InputDevice.SOURCE_GAMEPAD
                    || (s & InputDevice.SOURCE_JOYSTICK) == InputDevice.SOURCE_JOYSTICK) return true;
        }
        return false;
    }

    /** A controller was used: in AUTO the touch controls step aside. */
    public void controllerUsed() {
        if (mode != MODE_AUTO || !shown || editing) return;
        shown = false;
        releaseAll();
        invalidate();
    }

    // --- layout -------------------------------------------------------------------------

    private void load() {
        String s = prefs.getString(PREF_LAYOUT, "");
        for (String part : s.split(";")) {
            String[] kv = part.split(":");
            if (kv.length != 2) continue;
            String[] v = kv[1].split(",");
            if (v.length != 3) continue;
            for (Control c : controls) {
                if (!c.id.equals(kv[0])) continue;
                try {
                    c.x = clamp(Float.parseFloat(v[0]), 0, 1);
                    c.y = clamp(Float.parseFloat(v[1]), 0, 1);
                    c.size = clamp(Float.parseFloat(v[2]), 0.06f, 0.6f);
                } catch (NumberFormatException e) {
                    c.x = c.x0; c.y = c.y0; c.size = c.size0;
                }
            }
        }
    }

    private void save() {
        StringBuilder b = new StringBuilder();
        for (Control c : controls)
            b.append(c.id).append(':').append(c.x).append(',').append(c.y).append(',').append(c.size).append(';');
        prefs.edit().putString(PREF_LAYOUT, b.toString()).apply();
    }

    private static float clamp(float v, float lo, float hi) { return Math.max(lo, Math.min(hi, v)); }

    // --- touch --------------------------------------------------------------------------

    private Control at(float px, float py, boolean withMenu) {
        Control best = null;
        float bestD = Float.MAX_VALUE;
        for (Control c : controls) {
            float reach = c.stick ? (steerMode == STEER_DPAD ? 1.5f : 1.4f) : 1.15f;
            float r = c.radius(this) * reach;
            float d = (float) Math.hypot(px - c.cx(this), py - c.cy(this));
            if (d <= r && d / r < bestD) { best = c; bestD = d / r; }
        }
        if (best == null && withMenu) {
            float d = (float) Math.hypot(px - menuBtn.cx(this), py - menuBtn.cy(this));
            if (d <= menuBtn.radius(this) * 1.3f) best = menuBtn;
        }
        return best;
    }

    @Override
    public boolean onTouchEvent(MotionEvent e) {
        if (!shown) {
            // AUTO with the controls stepped aside: a touch brings them back.
            if (e.getActionMasked() == MotionEvent.ACTION_DOWN && mode == MODE_AUTO) {
                shown = true;
                invalidate();
            }
            return mode == MODE_AUTO;
        }
        if (editing) return edit(e);
        int i = e.getActionIndex(), id = e.getPointerId(i);
        switch (e.getActionMasked()) {
            case MotionEvent.ACTION_DOWN:
            case MotionEvent.ACTION_POINTER_DOWN: {
                Control c = at(e.getX(i), e.getY(i), true);
                if (c == menuBtn) { nativeMenu(); return true; }
                if (c == null) return e.getActionMasked() == MotionEvent.ACTION_POINTER_DOWN;
                fingers.put(id, c);
                lastPos.put(id, new float[] { e.getX(i), e.getY(i) });
                since.put(id, SystemClock.uptimeMillis());
                updateSteer();
                break;
            }
            case MotionEvent.ACTION_MOVE:
                for (int p = 0; p < e.getPointerCount(); p++) {
                    int pid = e.getPointerId(p);
                    Control c = fingers.get(pid);
                    if (c == null) continue;
                    float[] pos = lastPos.get(pid);
                    if (pos == null) lastPos.put(pid, pos = new float[2]);
                    pos[0] = e.getX(p);
                    pos[1] = e.getY(p);
                    if (c.stick) continue;
                    // A finger may slide from one button to the next.
                    Control now = at(e.getX(p), e.getY(p), false);
                    if (now != null && now != c && !now.stick) {
                        fingers.put(pid, now);
                        since.put(pid, SystemClock.uptimeMillis());
                    }
                }
                updateSteer();
                break;
            case MotionEvent.ACTION_UP:
            case MotionEvent.ACTION_POINTER_UP: {
                fingers.remove(id);
                lastPos.remove(id);
                since.delete(id);
                updateSteer();
                break;
            }
            case MotionEvent.ACTION_CANCEL:
                fingers.clear();
                lastPos.clear();
                since.clear();
                updateSteer();
                break;
        }
        tick();
        return true;
    }

    /** The steer control, recomputed from every finger on it. With Touch
     *  Steering on D-Pad it is left/right only (two fingers may hold both);
     *  with Joystick it is the old eight-way knob driven by the last such
     *  finger, with the knob drawn at its clamped offset. */
    private void updateSteer() {
        int bits = 0;
        boolean knob = false;
        for (int k = 0; k < fingers.size(); k++) {
            Control c = fingers.valueAt(k);
            if (!c.stick) continue;
            float[] p = lastPos.get(fingers.keyAt(k));
            if (p == null) continue;
            float r = c.radius(this);
            float dx = (p[0] - c.cx(this)) / r, dy = (p[1] - c.cy(this)) / r;
            if (steerMode == STEER_DPAD) {
                // Same split as the two drawn buttons: gap of 0.05r at centre.
                if (dx <= -0.05f) bits |= LEFT;
                else if (dx >= 0.05f) bits |= RIGHT;
                continue;
            }
            float len = (float) Math.hypot(dx, dy);
            float kk = len > 1 ? 1 / len : 1;
            knobX = dx * kk;
            knobY = dy * kk;
            knob = true;
            if (len > 0.28f) {
                double a = Math.atan2(dy, dx);       // 0 right, +pi/2 down
                double s = Math.PI / 8;
                if (a > -3 * s && a < 3 * s) bits |= RIGHT;
                if (a > 5 * s || a < -5 * s) bits |= LEFT;
                if (a > s && a < 7 * s) bits |= DOWN;
                if (a < -s && a > -7 * s) bits |= UP;
            }
        }
        if (!knob) knobX = knobY = 0;
        stickBits = bits;
    }

    /** What the fingers hold now; sent to the game when it changes. A combo keeps ticking. */
    private void tick() {
        removeCallbacks(tick);
        long now = SystemClock.uptimeMillis();
        int bits = stickBits;
        boolean combo = false;
        for (int k = 0; k < fingers.size(); k++) {
            Control c = fingers.valueAt(k);
            if (c.stick) continue;
            bits |= c.bits;
            if (c.tapBits != 0) {
                combo = true;
                long t = now - since.get(fingers.keyAt(k)) - COMBO_DELAY_MS;
                if (t >= 0 && (t / COMBO_TAP_MS) % 2 == 0) bits |= c.tapBits;
            }
        }
        hold(bits);
        if (combo) postDelayed(tick, 16);
        invalidate();
    }

    private void hold(int bits) {
        if (bits == sent || !linked) return;
        sent = bits;
        try {
            nativeHold(bits);
        } catch (UnsatisfiedLinkError e) {
            // A game library made before the touch controls: they can't reach it.
            linked = false;
            Log.w("touch", "the game library has no touch input", e);
        }
    }

    private void releaseAll() {
        fingers.clear();
        lastPos.clear();
        since.clear();
        stickBits = 0;
        knobX = knobY = 0;
        hold(0);
    }

    @Override
    protected void onDetachedFromWindow() {
        removeCallbacks(tick);
        releaseAll();
        super.onDetachedFromWindow();
    }

    // --- the editor ---------------------------------------------------------------------

    private void startEditing() {
        releaseAll();
        editing = true;
        picked = null;
        invalidate();
    }

    private boolean edit(MotionEvent e) {
        float px = e.getX(), py = e.getY();
        switch (e.getActionMasked()) {
            case MotionEvent.ACTION_DOWN: {
                for (int t = 0; t < tools.length; t++)
                    if (toolRects[t].contains(px, py)) { tool(t); return true; }
                Control c = at(px, py, false);
                picked = c;
                if (c != null) { grabX = px - c.cx(this); grabY = py - c.cy(this); }
                break;
            }
            case MotionEvent.ACTION_MOVE:
                if (picked != null) {
                    picked.x = clamp((px - grabX) / getWidth(), 0.02f, 0.98f);
                    picked.y = clamp((py - grabY) / getHeight(), 0.03f, 0.97f);
                }
                break;
        }
        invalidate();
        return true;
    }

    private void tool(int t) {
        switch (t) {
            case 0: case 1: {
                float f = t == 0 ? 1 / 1.15f : 1.15f;
                if (picked != null) picked.size = clamp(picked.size * f, 0.06f, 0.6f);
                else for (Control c : controls) c.size = clamp(c.size * f, 0.06f, 0.6f);
                break;
            }
            case 2:
                for (Control c : controls) { c.x = c.x0; c.y = c.y0; c.size = c.size0; }
                picked = null;
                break;
            case 3:
                editing = false;
                picked = null;
                save();
                updateVisibility();
                break;
        }
        invalidate();
    }

    // --- drawing ------------------------------------------------------------------------

    private boolean held(Control c) {
        for (int k = 0; k < fingers.size(); k++) if (fingers.valueAt(k) == c) return true;
        return false;
    }

    @Override
    protected void onDraw(Canvas g) {
        if (!shown) return;
        float h = getHeight();
        line.setStrokeWidth(Math.max(2f, h * 0.003f));
        for (Control c : controls) {
            float x = c.cx(this), y = c.cy(this), r = c.radius(this);
            boolean on = held(c);
            boolean sel = editing && c == picked;
            if (c.stick && steerMode == STEER_DPAD) {
                drawDpad(g, x, y, r, sel);
                continue;
            }
            fill.setColor(on ? 0x66FFFFFF : 0x40000000);
            g.drawCircle(x, y, r, fill);
            line.setColor(sel ? 0xFFE04040 : editing ? 0xCCFFFFFF : on ? 0xCCFFFFFF : 0x80FFFFFF);
            g.drawCircle(x, y, r, line);
            if (c.stick) {
                float kx = x, ky = y;
                if (on) { kx += knobX * r * 0.55f; ky += knobY * r * 0.55f; }
                fill.setColor(on ? 0x99FFFFFF : 0x55FFFFFF);
                g.drawCircle(kx, ky, r * 0.42f, fill);
                continue;
            }
            text.setColor(on ? 0xFFFFFFFF : 0xCCFFFFFF);
            float ts = r * (c.label.length() > 5 ? 0.34f : c.label.length() > 3 ? 0.42f : 0.55f);
            text.setTextSize(ts);
            String[] lines = c.label.split("\n");
            float y0 = y - (lines.length - 1) * ts * 0.55f + ts * 0.35f;
            for (int l = 0; l < lines.length; l++) g.drawText(lines[l], x, y0 + l * ts * 1.1f, text);
        }
        if (!editing) drawMenuButton(g);
        if (editing) drawEditor(g);
    }

    /** The D-pad shape of the steer control: two left/right arrow buttons in
     *  the old stick's footprint. The game gets the same LEFT/RIGHT actions
     *  the stick produced; no diagonal or vertical input is sent. */
    private void drawDpad(Canvas g, float x, float y, float r, boolean sel) {
        float hw = r * 1.2f, hh = r * 0.66f, gap = r * 0.05f, rad = hh * 0.55f;
        RectF left = new RectF(x - hw, y - hh, x - gap, y + hh);
        RectF right = new RectF(x + gap, y - hh, x + hw, y + hh);
        boolean lOn = (stickBits & LEFT) != 0, rOn = (stickBits & RIGHT) != 0;
        line.setColor(sel ? 0xFFE04040 : editing ? 0xCCFFFFFF : 0x80FFFFFF);
        fill.setColor(lOn ? 0x66FFFFFF : 0x40000000);
        g.drawRoundRect(left, rad, rad, fill);
        g.drawRoundRect(left, rad, rad, line);
        fill.setColor(rOn ? 0x66FFFFFF : 0x40000000);
        g.drawRoundRect(right, rad, rad, fill);
        g.drawRoundRect(right, rad, rad, line);
        float t = r * 0.30f;
        Path p = new Path();
        float lx = left.centerX(), rx = right.centerX();
        p.moveTo(lx - t * 0.8f, y);
        p.lineTo(lx + t * 0.7f, y - t);
        p.lineTo(lx + t * 0.7f, y + t);
        p.close();
        fill.setColor(lOn ? 0xFFFFFFFF : 0xCCFFFFFF);
        g.drawPath(p, fill);
        p.reset();
        p.moveTo(rx + t * 0.8f, y);
        p.lineTo(rx - t * 0.7f, y - t);
        p.lineTo(rx - t * 0.7f, y + t);
        p.close();
        fill.setColor(rOn ? 0xFFFFFFFF : 0xCCFFFFFF);
        g.drawPath(p, fill);
    }

    private void drawMenuButton(Canvas g) {
        float x = menuBtn.cx(this), y = menuBtn.cy(this), r = menuBtn.radius(this);
        fill.setColor(0x40000000);
        g.drawCircle(x, y, r, fill);
        line.setColor(0x90FFFFFF);
        g.drawCircle(x, y, r, line);
        text.setColor(0xE6FFFFFF);
        text.setTextSize(r * 0.5f);
        g.drawText("MENU", x, y + r * 0.18f, text);
    }

    private void drawEditor(Canvas g) {
        float w = getWidth(), h = getHeight();
        text.setTextSize(h * 0.034f);
        text.setColor(0xFFFFFFFF);
        g.drawText(picked == null ? "Drag a control to move it. SMALLER and BIGGER resize the one you touched, or all of them."
                : "Drag to move it. SMALLER and BIGGER resize it.", w / 2, h * 0.2f, text);
        float bw = w * 0.13f, bh = h * 0.085f, gap = w * 0.015f;
        float left = (w - tools.length * bw - (tools.length - 1) * gap) / 2, top = h * 0.24f;
        for (int t = 0; t < tools.length; t++) {
            RectF r = toolRects[t];
            r.set(left + t * (bw + gap), top, left + t * (bw + gap) + bw, top + bh);
            fill.setColor(t == 3 ? 0xCCA02020 : 0xB0202020);
            g.drawRoundRect(r, bh / 4, bh / 4, fill);
            line.setColor(0xCCFFFFFF);
            g.drawRoundRect(r, bh / 4, bh / 4, line);
            g.drawText(tools[t], r.centerX(), r.centerY() + h * 0.012f, text);
        }
    }
}
