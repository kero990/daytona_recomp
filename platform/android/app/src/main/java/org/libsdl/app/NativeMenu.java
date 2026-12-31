package org.libsdl.app;

import android.app.Activity;
import android.graphics.Color;
import android.graphics.drawable.GradientDrawable;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.KeyEvent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.AbsListView;
import android.widget.BaseAdapter;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ListView;
import android.widget.TextView;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/**
 * Native left-drawer settings menu for the Daytona mobile port.
 *
 * Pure Android framework widgets (no Material / androidx dependency). Receives
 * the whole hle_menu_item_t tree as JSON from src/native_menu.c and keeps the
 * sub-page navigation stack locally. Tapping a leaf closes the drawer and posts
 * its integer id to nativeChoose(); the game thread runs chosen(id), matching
 * the desktop menu_choose() model (and letting key rebind prompts re-open).
 *
 * Callbacks into C only push integers into an SPSC ring; they never call game
 * code on the UI thread.
 */
public final class NativeMenu {
    private static final int DRAWER_BG = 0xFF1B1E26;
    private static final int DIVIDER = 0x2EFFFFFF;
    private static final int ACCENT = 0xFF64B5F6;

    private static FrameLayout sOverlay;
    private static Activity sActivity;
    private static LinearLayout sPanel;
    private static ListView sList;
    private static TextView sTitle;
    private static TextView sBack;

    private static final ArrayList<Page> sStack = new ArrayList<>();
    private static final ArrayList<JSONObject> sRows = new ArrayList<>();
    private static final RowAdapter sAdapter = new RowAdapter();

    private static final class Page {
        final JSONArray items;
        final String title;
        Page(JSONArray items, String title) { this.items = items; this.title = title; }
    }

    private NativeMenu() {}

    private static native void nativeChoose(int id);
    private static native void nativeClosed();

    public static boolean isShowing() {
        return sOverlay != null;
    }

    public static void show(final Activity activity, final String json) {
        if (activity == null || json == null) return;
        activity.runOnUiThread(new Runnable() {
            @Override
            public void run() {
                try {
                    JSONArray root = new JSONArray(json);
                    sStack.clear();
                    sStack.add(new Page(root, isZh() ? "设置" : "Settings"));
                    if (sOverlay == null) buildOverlay(activity);
                    rebuildPage();
                    bringOverlayToFront(activity);
                } catch (Exception e) {
                    e.printStackTrace();
                }
            }
        });
    }

    public static void hide(final Activity activity) {
        Activity target = activity != null ? activity : sActivity;
        if (target == null) return;
        target.runOnUiThread(new Runnable() {
            @Override
            public void run() {
                removeOverlay();
            }
        });
    }

    /** Called from SDLActivity.dispatchKeyEvent. Returns true if consumed. */
    public static boolean onKeyEvent(final Activity activity, KeyEvent event) {
        if (sOverlay == null || event.getKeyCode() != KeyEvent.KEYCODE_BACK)
            return false;
        if (event.getAction() == KeyEvent.ACTION_DOWN && event.getRepeatCount() == 0) {
            activity.runOnUiThread(new Runnable() {
                @Override
                public void run() {
                    goBackOnUi();
                }
            });
        }
        return true; /* consume BACK up as well so SDL never sees it */
    }

    private static void buildOverlay(Activity activity) {
        sActivity = activity;
        FrameLayout overlay = new FrameLayout(activity);
        overlay.setLayoutParams(new ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        overlay.setClickable(true);
        overlay.setFocusable(true);

        View scrim = new View(activity);
        scrim.setBackgroundColor(0x99000000);
        scrim.setOnClickListener(new View.OnClickListener() {
            @Override public void onClick(View v) { dismissByUser(); }
        });
        overlay.addView(scrim, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        LinearLayout panel = new LinearLayout(activity);
        panel.setOrientation(LinearLayout.VERTICAL);
        panel.setBackgroundColor(DRAWER_BG);
        panel.setClickable(true);
        panel.setElevation(dp(activity, 16));
        sPanel = panel;

        /* Header */
        LinearLayout header = new LinearLayout(activity);
        header.setOrientation(LinearLayout.HORIZONTAL);
        header.setGravity(Gravity.CENTER_VERTICAL);
        header.setPadding(dp(activity, 6), 0, dp(activity, 6), 0);

        sBack = new TextView(activity);
        sBack.setText("‹ 返回");
        sBack.setTextColor(ACCENT);
        sBack.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16);
        sBack.setGravity(Gravity.CENTER);
        sBack.setPadding(dp(activity, 8), 0, dp(activity, 10), 0);
        sBack.setBackgroundResource(selectableBg(activity));
        sBack.setOnClickListener(new View.OnClickListener() {
            @Override public void onClick(View v) { goBackOnUi(); }
        });
        header.addView(sBack, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.MATCH_PARENT));

        sTitle = new TextView(activity);
        sTitle.setTextColor(Color.WHITE);
        sTitle.setTextSize(TypedValue.COMPLEX_UNIT_SP, 17);
        sTitle.setTypeface(sTitle.getTypeface(), android.graphics.Typeface.BOLD);
        sTitle.setSingleLine(true);
        sTitle.setGravity(Gravity.CENTER_VERTICAL);
        sTitle.setPadding(dp(activity, 4), 0, dp(activity, 4), 0);
        header.addView(sTitle, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f));

        TextView close = new TextView(activity);
        close.setText(isZh() ? "完成" : "Done");
        close.setTextColor(ACCENT);
        close.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16);
        close.setGravity(Gravity.CENTER);
        close.setPadding(dp(activity, 12), 0, dp(activity, 12), 0);
        close.setBackgroundResource(selectableBg(activity));
        close.setOnClickListener(new View.OnClickListener() {
            @Override public void onClick(View v) { dismissByUser(); }
        });
        header.addView(close, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.MATCH_PARENT));

        panel.addView(header, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, dp(activity, 52)));
        View line = new View(activity);
        line.setBackgroundColor(DIVIDER);
        panel.addView(line, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, dp(activity, 1)));

        sList = new ListView(activity);
        sList.setDividerHeight(0);
        sList.setDivider(null);
        sList.setBackgroundColor(DRAWER_BG);
        sList.setAdapter(sAdapter);
        sList.setOnItemClickListener(new android.widget.AdapterView.OnItemClickListener() {
            @Override public void onItemClick(android.widget.AdapterView<?> parent, View view, int position, long id) {
                if (position >= 0 && position < sRows.size()) {
                    JSONObject o = sRows.get(position);
                    if (o.optInt("sep", 0) != 1) onRowTapped(o);
                }
            }
        });
        panel.addView(sList, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));

        int screenW = activity.getResources().getDisplayMetrics().widthPixels;
        int drawerW = Math.min(dp(activity, 360), Math.max(dp(activity, 250), screenW * 38 / 100));
        FrameLayout.LayoutParams lp = new FrameLayout.LayoutParams(
                drawerW, ViewGroup.LayoutParams.MATCH_PARENT, Gravity.START);
        overlay.addView(panel, lp);

        sOverlay = overlay;
        SDLActivity.setTouchMenuHidden(true);
    }

    private static void bringOverlayToFront(Activity activity) {
        if (sOverlay == null) return;
        ViewGroup parent = (ViewGroup) sOverlay.getParent();
        if (parent == null) {
            View root = activity.findViewById(android.R.id.content);
            if (root instanceof ViewGroup) parent = (ViewGroup) root;
            if (parent == null) return;
            parent.addView(sOverlay, new ViewGroup.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        } else {
            sOverlay.bringToFront();
        }
        sOverlay.requestLayout();
        sOverlay.invalidate();
    }

    private static void rebuildPage() {
        sRows.clear();
        if (!sStack.isEmpty()) {
            JSONArray items = sStack.get(sStack.size() - 1).items;
            for (int i = 0; i < items.length(); i++) {
                JSONObject o = items.optJSONObject(i);
                if (o != null) sRows.add(o);
            }
            String title = sStack.get(sStack.size() - 1).title;
            if (sTitle != null) sTitle.setText(title);
        }
        if (sBack != null) sBack.setVisibility(sStack.size() > 1 ? View.VISIBLE : View.INVISIBLE);
        if (sList != null) sList.setSelection(0);
        sAdapter.notifyDataSetChanged();
    }

    private static void goBackOnUi() {
        if (sOverlay == null) return;
        if (sStack.size() > 1) {
            sStack.remove(sStack.size() - 1);
            rebuildPage();
        } else {
            dismissByUser();
        }
    }

    private static void dismissByUser() {
        removeOverlay();
        nativeClosed();
    }

    private static void removeOverlay() {
        if (sOverlay != null) {
            ViewGroup p = (ViewGroup) sOverlay.getParent();
            if (p != null) p.removeView(sOverlay);
            sOverlay = null;
            sStack.clear();
            SDLActivity.setTouchMenuHidden(false);
        }
    }

    private static boolean isZh() {
        return Locale.getDefault().getLanguage().startsWith("zh");
    }

    private static String labelOf(JSONObject o) {
        String label = o.optString("label", "");
        if (isZh()) {
            String l = o.optString("l", "");
            if (l.length() > 0) return l;
        }
        return label;
    }

    private static int dp(Activity a, int v) {
        return Math.round(v * a.getResources().getDisplayMetrics().density);
    }

    private static int selectableBg(Activity a) {
        TypedValue out = new TypedValue();
        a.getTheme().resolveAttribute(android.R.attr.selectableItemBackground, out, true);
        return out.resourceId;
    }

    private static final class RowAdapter extends BaseAdapter {
        @Override public int getCount() { return sRows.size(); }
        @Override public Object getItem(int position) { return sRows.get(position); }
        @Override public long getItemId(int position) { return position; }

        @Override public int getViewTypeCount() { return 2; }
        @Override public int getItemViewType(int position) {
            return sRows.get(position).optInt("sep", 0) == 1 ? 1 : 0;
        }
        @Override public boolean areAllItemsEnabled() { return false; }
        @Override public boolean isEnabled(int position) {
            return sRows.get(position).optInt("sep", 0) != 1;
        }

        @Override public View getView(int position, View convertView, ViewGroup parent) {
            final Activity a = sActivity;
            final JSONObject o = sRows.get(position);
            if (getItemViewType(position) == 1) {
                LinearLayout wrap = new LinearLayout(a);
                wrap.setPadding(dp(a, 16), dp(a, 6), dp(a, 16), dp(a, 6));
                View inner = new View(a);
                inner.setBackgroundColor(DIVIDER);
                wrap.addView(inner, new LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT, dp(a, 1)));
                return wrap;
            }

            LinearLayout row = new LinearLayout(a);
            row.setOrientation(LinearLayout.HORIZONTAL);
            row.setGravity(Gravity.CENTER_VERTICAL);
            int p = dp(a, 16);
            row.setPadding(p, 0, p, 0);
            row.setBackgroundResource(selectableBg(a));
            row.setMinimumHeight(dp(a, 48));

            TextView label = new TextView(a);
            label.setText(labelOf(o));
            label.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16);
            label.setTextColor(Color.WHITE);
            label.setSingleLine(true);
            row.addView(label, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));

            String hint = o.optString("h", "");
            if (hint.length() > 0) {
                TextView h = new TextView(a);
                h.setText(hint);
                h.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
                h.setTextColor(0xFF9AA0A6);
                h.setPadding(dp(a, 8), 0, 0, 0);
                row.addView(h);
            }
            if (o.optInt("c", 0) == 1) {
                TextView check = new TextView(a);
                check.setText("✓");
                check.setTextColor(ACCENT);
                check.setTextSize(TypedValue.COMPLEX_UNIT_SP, 17);
                check.setPadding(dp(a, 8), 0, 0, 0);
                row.addView(check);
            }
            if (o.optJSONArray("sub") != null) {
                TextView arrow = new TextView(a);
                arrow.setText("›");
                arrow.setTextColor(0xFFB0BEC5);
                arrow.setTextSize(TypedValue.COMPLEX_UNIT_SP, 20);
                arrow.setPadding(dp(a, 8), 0, 0, 0);
                row.addView(arrow);
            }

            return row;
        }
    }

    private static void onRowTapped(JSONObject o) {
        JSONArray sub = o.optJSONArray("sub");
        if (sub != null) {
            sStack.add(new Page(sub, labelOf(o)));
            rebuildPage();
            return;
        }
        int id = o.optInt("id", 0);
        if (id > 0) {
            removeOverlay();      /* close locally first; C may re-open for key capture */
            nativeChoose(id);
        }
    }
}
