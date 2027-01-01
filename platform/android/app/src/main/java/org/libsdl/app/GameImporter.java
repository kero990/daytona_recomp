package org.libsdl.app;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.ContentResolver;
import android.content.Context;
import android.content.DialogInterface;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.provider.DocumentsContract;
import android.util.Log;
import android.widget.Toast;

import java.io.BufferedInputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.zip.CRC32;
import java.util.zip.ZipEntry;
import java.util.zip.ZipException;
import java.util.zip.ZipInputStream;

/**
 * First-run game data import for the Daytona port.
 *
 * The APK ships NO game files. On first launch (or when an existing import is
 * incomplete) native code calls SDLActivity.requestGameImport(reason). We offer
 * two import sources through the Storage Access Framework:
 *   - a folder containing DAYTONA.EXE, RES_USA.DLL, COURSE0.BIN (etc.), or
 *   - a classic .zip archive holding that folder (with or without a single
 *     wrapping top-level folder).
 *
 * Everything lands in "<base>/game.import" first and is validated before
 * swapping into "<base>/game". An existing "game" directory is moved to
 * "game.old" and restored on failure, so a bad import never destroys a working
 * installation. Saves live outside "game" and are untouched.
 */
public final class GameImporter {
    private static final String TAG = "daytona";
    private static final int REQUEST_FOLDER = 0x4d5a; /* "MZ" */
    private static final int REQUEST_ZIP = 0x5a49;    /* "ZI" */

    private static final int MAX_ENTRIES = 20000;
    private static final long MAX_ENTRY_BYTES = 2L * 1024 * 1024 * 1024;
    private static final long MAX_TOTAL_BYTES = 8L * 1024 * 1024 * 1024;

    public static final int STATE_IDLE = 0;
    public static final int STATE_RUNNING = 1;
    public static final int STATE_DONE = 2;
    public static final int STATE_FAILED = 3;
    public static final int STATE_CANCELLED = 4;

    private static volatile int sState = STATE_IDLE;
    private static volatile String sPath = "";
    private static String sLastError = "";

    private GameImporter() {
    }

    /** Polled from native code (src/platform.c) via SDLActivity.gameImportState(). */
    public static int getState() {
        return sState;
    }

    public static String getPath() {
        return sPath;
    }

    private static void toast(final Context ctx, final String msg) {
        if (ctx == null) return;
        new Handler(Looper.getMainLooper()).post(new Runnable() {
            @Override
            public void run() {
                Toast.makeText(ctx.getApplicationContext(), msg, Toast.LENGTH_LONG).show();
            }
        });
    }

    public static void requestImport(Activity activity) {
        requestImport(activity, null);
    }

    /** May be called from any thread; the dialog itself runs on the UI thread. */
    public static void requestImport(final Activity activity, final String reason) {
        if (activity == null) {
            sState = STATE_FAILED;
            return;
        }
        sState = STATE_IDLE;
        sPath = "";
        activity.runOnUiThread(new Runnable() {
            @Override
            public void run() {
                try {
                    StringBuilder msg = new StringBuilder();
                    if (reason != null && reason.length() > 0) {
                        msg.append(reason).append("\n\n");
                    }
                    if (sLastError != null && sLastError.length() > 0) {
                        msg.append("上次导入失败：").append(sLastError).append("\n\n");
                    }
                    msg.append("本应用不包含游戏本体。请导入你自己合法持有的原版游戏文件：\n")
                       .append("• 文件夹：包含 DAYTONA.EXE、RES_USA.DLL 及全部 *.BIN 数据文件的目录\n")
                       .append("• ZIP 压缩包：直接打包上述文件夹（可以带一层外层目录）\n\n")
                       .append("需要 DAYTONA.EXE、RES_USA.DLL 和 COURSE0.BIN（赛道数据）。DAYTONA.INI 会自动生成，无需提供。\n")
                       .append("文件只会复制到本应用的私有目录。");

                    AlertDialog.Builder b = new AlertDialog.Builder(activity);
                    b.setTitle("导入游戏文件");
                    b.setMessage(msg.toString());
                    b.setPositiveButton("选择文件夹", new DialogInterface.OnClickListener() {
                        @Override
                        public void onClick(DialogInterface d, int w) {
                            openFolderPicker(activity);
                        }
                    });
                    b.setNeutralButton("选择 ZIP 包", new DialogInterface.OnClickListener() {
                        @Override
                        public void onClick(DialogInterface d, int w) {
                            openZipPicker(activity);
                        }
                    });
                    b.setNegativeButton("退出", new DialogInterface.OnClickListener() {
                        @Override
                        public void onClick(DialogInterface d, int w) {
                            sState = STATE_CANCELLED;
                        }
                    });
                    b.setCancelable(false);
                    b.show();
                } catch (Exception e) {
                    Log.e(TAG, "cannot show import dialog", e);
                    sState = STATE_FAILED;
                }
            }
        });
    }

    private static void openFolderPicker(Activity activity) {
        try {
            Intent i = new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE);
            i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION
                    | Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION);
            activity.startActivityForResult(i, REQUEST_FOLDER);
        } catch (Exception e) {
            Log.e(TAG, "cannot open folder picker", e);
            sLastError = "无法打开文件夹选择器：" + e.getMessage();
            sState = STATE_FAILED;
            toast(activity, sLastError);
        }
    }

    private static void openZipPicker(Activity activity) {
        try {
            Intent i = new Intent(Intent.ACTION_OPEN_DOCUMENT);
            i.addCategory(Intent.CATEGORY_OPENABLE);
            i.setType("*/*");
            if (Build.VERSION.SDK_INT >= 19) {
                i.putExtra(Intent.EXTRA_MIME_TYPES, new String[]{
                        "application/zip", "application/x-zip-compressed",
                        "application/octet-stream"
                });
            }
            activity.startActivityForResult(i, REQUEST_ZIP);
        } catch (Exception e) {
            Log.e(TAG, "cannot open zip picker", e);
            sLastError = "无法打开文件选择器：" + e.getMessage();
            sState = STATE_FAILED;
            toast(activity, sLastError);
        }
    }

    /** Forwarded by SDLActivity.onActivityResult(). Returns true if handled. */
    public static boolean onActivityResult(int requestCode, int resultCode, Intent data) {
        if (requestCode != REQUEST_FOLDER && requestCode != REQUEST_ZIP) return false;
        final boolean isZip = (requestCode == REQUEST_ZIP);
        final Context ctx = SDLActivity.getContext();
        if (resultCode != Activity.RESULT_OK || data == null || data.getData() == null) {
            /* User backed out of the picker: keep them in the import loop. */
            toast(ctx, "未选择文件，可重新导入");
            sState = STATE_FAILED;
            return true;
        }
        final Uri uri = data.getData();
        if (ctx == null) {
            sState = STATE_FAILED;
            return true;
        }
        try {
            if (resultCode == Activity.RESULT_OK) {
                int takeFlags = data.getFlags() & (Intent.FLAG_GRANT_READ_URI_PERMISSION
                        | Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
                ctx.getContentResolver().takePersistableUriPermission(uri, takeFlags);
            }
        } catch (Exception ignored) {
            /* transient read grant for the current session still works */
        }
        sState = STATE_RUNNING;
        final Context app = ctx.getApplicationContext();
        toast(app, isZip ? "正在解压 ZIP 游戏包…" : "正在导入游戏文件夹…");
        new Thread(new Runnable() {
            @Override
            public void run() {
                runImport(app, uri, isZip);
            }
        }, isZip ? "GameZipImport" : "GameFolderImport").start();
        return true;
    }

    private static void runImport(Context app, Uri uri, boolean isZip) {
        File tmp = null;
        try {
            File base = app.getExternalFilesDir(null);
            if (base == null) base = app.getFilesDir();
            if (!base.isDirectory() && !base.mkdirs() && !base.isDirectory())
                throw new Exception("无法访问存储目录 " + base);

            tmp = new File(base, "game.import");
            deleteTree(tmp);
            if (!tmp.mkdirs() && !tmp.isDirectory())
                throw new Exception("无法创建导入临时目录");

            ContentResolver cr = app.getContentResolver();
            if (isZip) {
                unzipSaf(cr, uri, tmp);
            } else {
                copyTree(cr, uri, DocumentsContract.getTreeDocumentId(uri), tmp, 0);
            }

            installStaged(base, tmp);
            tmp = null;
            sLastError = "";
            sPath = new File(base, "game").getAbsolutePath();
            sState = STATE_DONE;
            toast(app, "游戏文件导入完成");
            Log.i(TAG, "game data imported to " + sPath);
        } catch (Exception e) {
            Log.e(TAG, "game import failed", e);
            String m = e.getMessage();
            if (m == null || m.length() == 0) m = e.toString();
            sLastError = m;
            deleteTree(tmp);
            sState = STATE_FAILED;
            toast(app, "导入失败：" + m);
        }
    }

    /** Validate staged tree, flatten an outer wrapper folder, swap atomically-ish. */
    private static void installStaged(File base, File tmp) throws Exception {
        File gameRoot = findGameRoot(tmp);
        if (gameRoot == null) {
            throw new Exception("导入内容里找不到完整的游戏文件（需要 DAYTONA.EXE、RES_USA.DLL 和 COURSE0.BIN）");
        }
        File staged = tmp;
        if (!gameRoot.equals(tmp)) {
            staged = new File(base, "game.final");
            deleteTree(staged);
            if (!gameRoot.renameTo(staged)) {
                copyLocalTree(gameRoot, staged);
            }
            /* Only the wrapper directory is discarded; when the boot files sit
             * directly in tmp (a picked game folder, or a ZIP without a top
             * folder) staged *is* tmp and must survive for the move below. */
            deleteTree(tmp);
        }
        canonicalizeBootFiles(staged);

        File dst = new File(base, "game");
        File old = new File(base, "game.old");
        deleteTree(old);
        boolean hadOld = dst.isDirectory();
        if (hadOld && !dst.renameTo(old)) {
            throw new Exception("无法备份原有游戏目录，请检查存储空间");
        }
        boolean moved = staged.renameTo(dst);
        if (!moved) {
            try {
                copyLocalTree(staged, dst);
                moved = dst.isDirectory();
            } catch (Exception ignored) {
                moved = false;
            }
        }
        if (!moved || findGameRoot(dst) == null || !dst.equals(findGameRoot(dst))) {
            deleteTree(dst);
            if (hadOld) old.renameTo(dst);
            throw new Exception("写入游戏目录失败，已恢复原有文件");
        }
        deleteTree(staged);
        deleteTree(old);
    }

    private static File findGameRoot(File dir) {
        if (dir == null) return null;
        if (hasBootFiles(dir)) return dir;
        File[] kids = dir.listFiles();
        if (kids != null) {
            for (File f : kids) {
                if (f.isDirectory() && hasBootFiles(f)) return f;
            }
        }
        return null;
    }

    private static boolean hasBootFiles(File dir) {
        return findCi(dir, "DAYTONA.EXE") != null
                && findCi(dir, "RES_USA.DLL") != null
                && findCi(dir, "COURSE0.BIN") != null;
    }

    /**
     * The three required files are matched without regard to case (Windows is
     * case-insensitive), then renamed to their canonical upper-case spelling
     * so every later host lookup sees the same names as the retail install.
     */
    private static void canonicalizeBootFiles(File dir) {
        if (dir == null) return;
        String[] wanted = { "DAYTONA.EXE", "RES_USA.DLL", "COURSE0.BIN" };
        for (String want : wanted) {
            File direct = new File(dir, want);
            if (direct.isFile()) continue;
            File found = findCi(dir, want);
            if (found != null && !found.equals(direct)) found.renameTo(direct);
        }
    }

    private static File findCi(File dir, String name) {
        File direct = new File(dir, name);
        if (direct.isFile()) return direct;
        File[] kids = dir.listFiles();
        if (kids != null) {
            for (File f : kids) {
                if (f.isFile() && f.getName().equalsIgnoreCase(name)) return f;
            }
        }
        return null;
    }

    private static void copyTree(ContentResolver cr, Uri tree, String docId, File dst, int depth)
            throws Exception {
        if (depth > 12) throw new Exception("文件夹层级过深");
        Uri children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, docId);
        List<String[]> entries = new ArrayList<>();
        Cursor c = null;
        try {
            c = cr.query(children, new String[]{
                    DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                    DocumentsContract.Document.COLUMN_MIME_TYPE
            }, null, null, null);
            if (c == null) return;
            while (c.moveToNext()) {
                entries.add(new String[]{c.getString(0), c.getString(1), c.getString(2)});
            }
        } finally {
            if (c != null) c.close();
        }
        for (String[] e : entries) {
            String id = e[0], name = e[1], mime = e[2];
            if (id == null || name == null) continue;
            if (name.equals(".") || name.equals("..")) continue;
            if (name.indexOf('/') >= 0 || name.indexOf('\\') >= 0) continue;
            if (DocumentsContract.Document.MIME_TYPE_DIR.equals(mime)) {
                File sub = new File(dst, name);
                if (!sub.mkdirs() && !sub.isDirectory()) {
                    throw new Exception("无法创建目录 " + sub);
                }
                copyTree(cr, tree, id, sub, depth + 1);
            } else {
                Uri doc = DocumentsContract.buildDocumentUriUsingTree(tree, id);
                InputStream in = cr.openInputStream(doc);
                if (in == null) throw new Exception("无法读取 " + name);
                File outFile = new File(dst, name);
                OutputStream out = new FileOutputStream(outFile);
                try {
                    copyStream(in, out);
                } finally {
                    try {
                        out.close();
                    } finally {
                        in.close();
                    }
                }
            }
        }
    }

    private static void copyStream(InputStream in, OutputStream out) throws IOException {
        byte[] buf = new byte[65536];
        int n;
        while ((n = in.read(buf)) != -1) {
            if (n > 0) out.write(buf, 0, n);
        }
    }

    private static void unzipSaf(ContentResolver cr, Uri zipUri, File dst) throws Exception {
        InputStream raw = cr.openInputStream(zipUri);
        if (raw == null) throw new Exception("无法读取所选 ZIP 文件");
        ZipInputStream zin = new ZipInputStream(new BufferedInputStream(raw, 65536));
        int entries = 0, files = 0;
        long total = 0;
        byte[] buf = new byte[65536];
        try {
            for (;;) {
                ZipEntry e = zin.getNextEntry();
                if (e == null) break;
                if (++entries > MAX_ENTRIES)
                    throw new Exception("ZIP 内文件数量异常（超过 " + MAX_ENTRIES + "）");

                String name = safeZipPath(e.getName());
                if (name == null || isZipJunk(name)) {
                    zin.closeEntry();
                    continue;
                }
                File out = new File(dst, name);
                /* belt-and-braces canonical containment check */
                String canon = out.getCanonicalPath();
                String rootCanon = dst.getCanonicalPath() + File.separator;
                if (!canon.startsWith(rootCanon))
                    throw new Exception("ZIP 包含非法路径：" + name);

                if (e.isDirectory() || name.endsWith("/")) {
                    if (!out.isDirectory() && !out.mkdirs())
                        throw new Exception("无法创建目录 " + name);
                    zin.closeEntry();
                    continue;
                }
                File parent = out.getParentFile();
                if (parent != null && !parent.isDirectory() && !parent.mkdirs())
                    throw new Exception("无法创建目录 " + parent.getName());

                CRC32 crc = new CRC32();
                long written = 0;
                OutputStream fos = new FileOutputStream(out);
                try {
                    for (;;) {
                        int n = zin.read(buf);
                        if (n < 0) break;
                        fos.write(buf, 0, n);
                        crc.update(buf, 0, n);
                        written += n;
                        total += n;
                        if (written > MAX_ENTRY_BYTES || total > MAX_TOTAL_BYTES)
                            throw new Exception("ZIP 解压后体积异常，已中止");
                    }
                } catch (ZipException ze) {
                    throw new Exception("ZIP 文件损坏或 CRC 校验失败（" + name + "）");
                } finally {
                    fos.close();
                }
                long expected = e.getCrc();
                if (expected != -1 && crc.getValue() != expected)
                    throw new Exception("ZIP 文件校验和不符（" + name + "）");
                files++;
                zin.closeEntry();
            }
        } catch (ZipException ze) {
            throw new Exception("不是有效的 ZIP 文件或压缩格式不受支持：" + ze.getMessage());
        } finally {
            try {
                zin.close();
            } catch (Exception ignored) {}
        }
        if (files == 0)
            throw new Exception("ZIP 压缩包里没有找到文件");
    }

    /** Return a safe relative path with '/' separators, or null to skip. */
    private static String safeZipPath(String rawName) {
        if (rawName == null) return null;
        String name = rawName.replace('\\', '/');
        if (name.length() == 0 || name.charAt(0) == '/') return null;
        int slash = name.indexOf('/');
        String first = slash >= 0 ? name.substring(0, slash) : name;
        if (first.indexOf(':') >= 0) return null; /* drive letter */
        String[] parts = name.split("/");
        StringBuilder sb = new StringBuilder();
        for (String p : parts) {
            if (p.length() == 0 || p.equals(".")) continue;
            if (p.equals("..")) return null;
            if (sb.length() > 0) sb.append('/');
            sb.append(p);
        }
        if (sb.length() == 0) return null;
        return sb.toString() + (name.endsWith("/") ? "/" : "");
    }

    private static boolean isZipJunk(String rel) {
        String lower = rel.toLowerCase(Locale.ROOT);
        return lower.startsWith("__macosx/") || lower.contains("/__macosx/")
                || lower.endsWith(".ds_store") || lower.equals(".ds_store");
    }

    private static void copyLocalTree(File src, File dst) throws IOException {
        if (src.isDirectory()) {
            if (!dst.isDirectory() && !dst.mkdirs() && !dst.isDirectory())
                throw new IOException("cannot mkdir " + dst);
            File[] kids = src.listFiles();
            if (kids != null) {
                for (File k : kids) copyLocalTree(k, new File(dst, k.getName()));
            }
        } else {
            File parent = dst.getParentFile();
            if (parent != null && !parent.isDirectory()) parent.mkdirs();
            InputStream in = new FileInputStream(src);
            try {
                OutputStream out = new FileOutputStream(dst);
                try {
                    copyStream(in, out);
                } finally {
                    out.close();
                }
            } finally {
                in.close();
            }
        }
    }

    private static void deleteTree(File f) {
        if (f == null) return;
        File[] kids = f.listFiles();
        if (kids != null) {
            for (File k : kids) deleteTree(k);
        }
        f.delete();
    }
}
