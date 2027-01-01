/*
 * daytona_ios_ui.m - native UIKit helpers for the iOS build.
 *
 *  - daytona_ios_log_init(): redirect stderr to Documents/daytona.log so the
 *    launcher diagnostics are readable on a device without Xcode.
 *  - daytona_ios_show_import_guide(): in-app screen with the steps for copying
 *    the original game files into the app's Documents folder (visible in the
 *    Files app / Finder file sharing) and a "re-check" button.  The app bundle
 *    ships no game data (see src/platform.c).
 *  - DaytonaTouchPadView: the on-screen controls (left/right D-pad or old
 *    stick + GAS/BRK + SHIFT+/- + ENTER at bottom centre + V1-V4 + MENU),
 *    matching TouchPad.java on Android.  Touches call
 *    daytona_touch_set_bits() (src/touch_pad.c), so they feed the same
 *    DAYTONA.INI key map.  MENU opens the host menu.
 *
 * The app adopts the UIScene lifecycle (see platform/ios/Info.plist.in and
 * tools/patch_sdl2_ios.py), so windows must be created with
 * -[UIWindow initWithWindowScene:] and shown on the connected scene.
 */
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

#include "input_bridge.h"
#include "touch_pad.h"

/* ------------------------------------------------------------------------- */
/* stderr -> Documents/daytona.log                                           */
/* ------------------------------------------------------------------------- */
void daytona_ios_log_init(void)
{
    @autoreleasepool {
        NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
        NSString *path = [dir stringByAppendingPathComponent:@"daytona.log"];

        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        if (freopen([path fileSystemRepresentation], "w", stderr) == NULL) {
            path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"daytona.log"];
            freopen([path fileSystemRepresentation], "w", stderr);
        }
        setvbuf(stderr, NULL, _IOLBF, 0);
        fprintf(stderr, "[ios] log: %s\n", [path UTF8String]);
        fflush(stderr);
    }
}

/* ------------------------------------------------------------------------- */
/* Import guide                                                              */
/* ------------------------------------------------------------------------- */
static BOOL g_guide_done;
static int g_guide_retry;
static NSString *g_guide_reason;
static __weak UITextView *g_guide_body;
static NSString *daytona_guide_body_string(void);

/* src/game_zip.c: classic ZIP inflate + CRC32 into dst_dir. Returns >0 or -1. */
int daytona_extract_zip(const char *zip_path, const char *dst_dir, char *err, size_t errsz);

@interface DaytonaImportGuideController : UIViewController <UIDocumentPickerDelegate>
@property (nonatomic, strong) UIStackView *buttonsStack;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, assign) BOOL pickingZip;
@property (nonatomic, assign) BOOL importBusy;
@end

@implementation DaytonaImportGuideController

- (UIButton *)buttonWithTitle:(NSString *)title
                       action:(SEL)action
                      primary:(BOOL)primary
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont boldSystemFontOfSize:17.0];
    b.titleLabel.adjustsFontSizeToFitWidth = YES;
    b.titleLabel.minimumScaleFactor = 0.7;
    b.layer.cornerRadius = 10.0;
    b.contentEdgeInsets = UIEdgeInsetsMake(10.0, 14.0, 10.0, 14.0);
    if (primary) {
        b.backgroundColor = [UIColor colorWithRed:0.84f green:0.25f blue:0.20f alpha:1.0f];
    } else {
        b.backgroundColor = [UIColor colorWithWhite:0.22f alpha:1.0f];
    }
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)viewDidLoad
{
    [super viewDidLoad];

    self.view.backgroundColor = [UIColor colorWithRed:0.07f green:0.08f blue:0.11f alpha:1.0f];

    UILabel *title = [[UILabel alloc] init];
    title.text = @"需要导入游戏文件";
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont boldSystemFontOfSize:26.0];
    title.textAlignment = NSTextAlignmentCenter;
    title.translatesAutoresizingMaskIntoConstraints = NO;

    UITextView *body = [[UITextView alloc] init];
    body.editable = NO;
    body.selectable = NO;
    body.scrollEnabled = YES;
    body.backgroundColor = [UIColor clearColor];
    body.textColor = [UIColor colorWithWhite:0.93f alpha:1.0f];
    body.font = [UIFont systemFontOfSize:15.0];
    body.textContainerInset = UIEdgeInsetsMake(0.0, 0.0, 0.0, 0.0);
    body.text = daytona_guide_body_string();
    g_guide_body = body;
    body.translatesAutoresizingMaskIntoConstraints = NO;

    self.statusLabel = [[UILabel alloc] init];
    self.statusLabel.textColor = [UIColor colorWithRed:1.0f green:0.8f blue:0.35f alpha:1.0f];
    self.statusLabel.font = [UIFont systemFontOfSize:14.0f];
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.numberOfLines = 2;
    self.statusLabel.translatesAutoresizingMaskIntoConstraints = NO;

    UIButton *folderBtn = [self buttonWithTitle:@"选择游戏文件夹"
                                         action:@selector(folderImportTapped)
                                        primary:YES];
    UIButton *zipBtn = [self buttonWithTitle:@"选择 ZIP 包"
                                     action:@selector(zipImportTapped)
                                    primary:YES];
    UIStackView *importRow = [[UIStackView alloc] initWithArrangedSubviews:@[folderBtn, zipBtn]];
    importRow.axis = UILayoutConstraintAxisHorizontal;
    importRow.spacing = 12.0;
    importRow.distribution = UIStackViewDistributionFillEqually;

    UIButton *filesBtn = [self buttonWithTitle:@"打开“文件”App"
                                       action:@selector(filesTapped)
                                      primary:NO];
    UIButton *retryBtn = [self buttonWithTitle:@"重新检查"
                                       action:@selector(retryTapped)
                                      primary:NO];
    UIButton *quitBtn = [self buttonWithTitle:@"退出"
                                       action:@selector(quitTapped)
                                      primary:NO];
    UIStackView *manualRow = [[UIStackView alloc] initWithArrangedSubviews:@[filesBtn, retryBtn, quitBtn]];
    manualRow.axis = UILayoutConstraintAxisHorizontal;
    manualRow.spacing = 12.0;
    manualRow.distribution = UIStackViewDistributionFillEqually;

    self.buttonsStack = [[UIStackView alloc] initWithArrangedSubviews:@[importRow, manualRow]];
    self.buttonsStack.axis = UILayoutConstraintAxisVertical;
    self.buttonsStack.spacing = 10.0;
    self.buttonsStack.translatesAutoresizingMaskIntoConstraints = NO;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[title, body, self.statusLabel, self.buttonsStack]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10.0;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:12.0],
        [stack.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-12.0],
        [stack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:28.0],
        [stack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-28.0],
        [title.heightAnchor constraintGreaterThanOrEqualToConstant:30.0],
        [self.statusLabel.heightAnchor constraintEqualToConstant:34.0],
        [self.buttonsStack.heightAnchor constraintEqualToConstant:98.0],
    ]];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations
{
    return UIInterfaceOrientationMaskLandscape;
}

- (BOOL)prefersStatusBarHidden
{
    return YES;
}

- (void)filesTapped
{
    /* Opens the Files app; harmless if the system ignores the scheme. */
    NSURL *url = [NSURL URLWithString:@"shareddocuments://"];
    if (url != nil) {
        [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
    }
}

- (void)retryTapped
{
    if (self.importBusy) return;
    g_guide_retry = 1;
    g_guide_done = YES;
}

/* --- direct folder / ZIP import via UIDocumentPicker ----------------------- */

static NSString *const kDocsDir = @"Documents";

static NSString *guide_docs_path(void)
{
    return [NSHomeDirectory() stringByAppendingPathComponent:kDocsDir];
}

static NSString *guide_body_detail(void)
{
    if (g_guide_reason != nil && g_guide_reason.length > 0) {
        return [NSString stringWithFormat:@"\n⚠️ 当前检测到的问题：%@\n\n", g_guide_reason];
    }
    return @"\n";
}

static NSString *daytona_guide_body_string(void)
{
    return [guide_body_detail() stringByAppendingString:
        @"本应用不包含游戏本体，请导入你合法持有的原版游戏文件。\n\n"
         "最方便的方式（点下方按钮）：\n"
         "• “选择游戏文件夹”：选择包含 DAYTONA.EXE、RES_USA.DLL 和全部数据文件的目录。\n"
         "• “选择 ZIP 包”：选择直接打包上述文件夹得到的 .zip 压缩包（可带一层外层目录）。\n"
         "必需文件：DAYTONA.EXE、RES_USA.DLL、COURSE0.BIN。DAYTONA.INI 会自动生成，无需提供。\n\n"
         "手动方式：\n"
         "把游戏文件通过“文件”App 或电脑（访达文件共享 / iTunes 文件共享）拷进本应用的 Daytona 文件夹（根目录或子文件夹均可），然后点“重新检查”。\n"
         "CD 音乐可选：把转成 WAV 的音轨放进游戏目录下的 cdda 子文件夹。"];
}

static BOOL dir_has_boot_files(NSString *dir)
{
    NSArray *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil];
    BOOL exe = NO, dll = NO, c0 = NO;
    for (NSString *n in names) {
        NSString *low = [n lowercaseString];
        if ([low isEqualToString:@"daytona.exe"]) exe = YES;
        else if ([low isEqualToString:@"res_usa.dll"]) dll = YES;
        else if ([low isEqualToString:@"course0.bin"]) c0 = YES;
    }
    return exe && dll && c0;
}

static NSString *find_game_root(NSString *dir)
{
    if (dir_has_boot_files(dir)) return dir;
    NSArray *kids = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil];
    for (NSString *n in kids) {
        NSString *sub = [dir stringByAppendingPathComponent:n];
        BOOL isDir = NO;
        if ([[NSFileManager defaultManager] fileExistsAtPath:sub isDirectory:&isDir] && isDir &&
            dir_has_boot_files(sub))
            return sub;
    }
    return nil;
}

static BOOL copy_dir_recursive(NSString *src, NSString *dst, NSError **err)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:src isDirectory:&isDir]) return NO;
    if (isDir) {
        if (![fm createDirectoryAtPath:dst withIntermediateDirectories:YES attributes:nil error:err])
            return NO;
        NSArray *kids = [fm contentsOfDirectoryAtPath:src error:err];
        if (!kids) return NO;
        for (NSString *k in kids) {
            if ([k isEqualToString:@"."] || [k isEqualToString:@".."]) continue;
            if (!copy_dir_recursive([src stringByAppendingPathComponent:k],
                                    [dst stringByAppendingPathComponent:k], err))
                return NO;
        }
        return YES;
    }
    if ([fm fileExistsAtPath:dst]) [fm removeItemAtPath:dst error:nil];
    return [fm copyItemAtPath:src toPath:dst error:err];
}

/* Find `want` in dir without regard to case (Windows-style lookup). */
static NSString *find_ci_in_dir(NSString *dir, NSString *want)
{
    NSString *direct = [dir stringByAppendingPathComponent:want];
    if ([[NSFileManager defaultManager] fileExistsAtPath:direct]) return direct;
    NSArray *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil];
    for (NSString *n in names) {
        if ([n caseInsensitiveCompare:want] == NSOrderedSame)
            return [dir stringByAppendingPathComponent:n];
    }
    return nil;
}

/* Rename the required boot files to their canonical upper-case spelling after
 * a case-insensitive match, so everything downstream sees retail names. */
static void canonicalize_boot_files(NSString *dir)
{
    if (dir == nil) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray *wanted = @[@"DAYTONA.EXE", @"RES_USA.DLL", @"COURSE0.BIN"];
    for (NSString *want in wanted) {
        NSString *direct = [dir stringByAppendingPathComponent:want];
        if ([fm fileExistsAtPath:direct]) continue;
        NSString *found = find_ci_in_dir(dir, want);
        if (found != nil) [fm moveItemAtPath:found toPath:direct error:nil];
    }
}

static BOOL install_staged_game(NSString *staging, NSString **errOut)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *docs = guide_docs_path();
    NSString *root = find_game_root(staging);
    if (!root) {
        *errOut = @"导入内容里找不到完整的游戏文件（需要 DAYTONA.EXE、RES_USA.DLL 和 COURSE0.BIN）";
        return NO;
    }

    NSString *staged = staging;
    if (![root isEqualToString:staging]) {
        staged = [docs stringByAppendingPathComponent:@".game.final"];
        [fm removeItemAtPath:staged error:nil];
        if (![fm moveItemAtPath:root toPath:staged error:nil]) {
            if (!copy_dir_recursive(root, staged, nil)) {
                *errOut = @"移动解压后的文件失败";
                return NO;
            }
        }
        /* Only the wrapper directory goes away. When the boot files sit
         * directly in staging (picked folder / ZIP without a top folder),
         * staged == staging and deleting it here lost the whole import. */
        [fm removeItemAtPath:staging error:nil];
    }
    canonicalize_boot_files(staged);

    NSString *dst = [docs stringByAppendingPathComponent:@"game"];
    NSString *old = [docs stringByAppendingPathComponent:@".game.old"];
    [fm removeItemAtPath:old error:nil];
    BOOL hadOld = [fm fileExistsAtPath:dst];
    if (hadOld && ![fm moveItemAtPath:dst toPath:old error:nil]) {
        *errOut = @"无法备份原有游戏目录（请检查剩余存储空间）";
        return NO;
    }
    if (![fm moveItemAtPath:staged toPath:dst error:nil]) {
        if (!copy_dir_recursive(staged, dst, nil)) {
            [fm removeItemAtPath:dst error:nil];
            if (hadOld) [fm moveItemAtPath:old toPath:dst error:nil];
            *errOut = @"写入游戏目录失败，已恢复原文件";
            return NO;
        }
        [fm removeItemAtPath:staged error:nil];
    }
    if (!dir_has_boot_files(dst)) {
        [fm removeItemAtPath:dst error:nil];
        if (hadOld) [fm moveItemAtPath:old toPath:dst error:nil];
        *errOut = @"安装校验未通过，已恢复原文件";
        return NO;
    }
    [fm removeItemAtPath:old error:nil];
    [fm removeItemAtPath:staged error:nil];
    return YES;
}

- (void)setImportBusyUI:(BOOL)busy status:(NSString *)status ok:(BOOL)ok
{
    self.importBusy = busy;
    self.buttonsStack.userInteractionEnabled = !busy;
    self.buttonsStack.alpha = busy ? 0.55f : 1.0f;
    self.statusLabel.text = status ?: @"";
    self.statusLabel.textColor = ok
        ? [UIColor colorWithRed:0.4f green:0.9f blue:0.55f alpha:1.0f]
        : [UIColor colorWithRed:1.0f green:0.55f blue:0.45f alpha:1.0f];
    if (busy) {
        self.statusLabel.textColor = [UIColor colorWithRed:1.0f green:0.85f blue:0.4f alpha:1.0f];
    }
}

- (void)folderImportTapped
{
    if (self.importBusy) return;
    self.pickingZip = NO;
    [self presentPickerOfTypes:@[@"public.folder"] mode:UIDocumentPickerModeOpen];
}

- (void)zipImportTapped
{
    if (self.importBusy) return;
    self.pickingZip = YES;
    [self presentPickerOfTypes:@[@"public.zip-archive", @"public.archive"] mode:UIDocumentPickerModeImport];
}

- (void)presentPickerOfTypes:(NSArray *)types mode:(UIDocumentPickerMode)mode
{
    @try {
        UIDocumentPickerViewController *p =
            [[UIDocumentPickerViewController alloc] initWithDocumentTypes:types inMode:mode];
        p.delegate = self;
        p.modalPresentationStyle = UIModalPresentationFullScreen;
        [self presentViewController:p animated:YES completion:nil];
    } @catch (NSException *e) {
        [self setImportBusyUI:NO status:[NSString stringWithFormat:@"无法打开文件选择器：%@", e.reason] ok:NO];
    }
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    (void)controller;
    if (urls.count > 0) [self runImportWithURL:urls.firstObject];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentAtURL:(NSURL *)url
{
    (void)controller;
    if (url) [self runImportWithURL:url];
}

- (void)runImportWithURL:(NSURL *)url
{
    if (!url) return;
    BOOL isZip = self.pickingZip;
    BOOL accessed = [url startAccessingSecurityScopedResource];
    NSString *srcPath = url.path;

    /* Safety: never copy the Documents folder (or staging itself) into itself. */
    NSString *docs = guide_docs_path();
    NSString *staging = [docs stringByAppendingPathComponent:@".game.import"];
    if (!isZip) {
        if ([srcPath isEqualToString:docs] || [staging hasPrefix:[srcPath stringByAppendingString:@"/"]]) {
            if (accessed) [url stopAccessingSecurityScopedResource];
            [self setImportBusyUI:NO status:@"请不要直接选择 Daytona 根目录；请进入存放游戏文件的子文件夹选择，或点“重新检查”。" ok:NO];
            return;
        }
        /* If the user picked the already-installed game folder, just finish. */
        if (dir_has_boot_files(srcPath)) {
            if (accessed) [url stopAccessingSecurityScopedResource];
            g_guide_retry = 1;
            g_guide_done = YES;
            return;
        }
    }

    [self setImportBusyUI:YES status:@"正在导入游戏文件，请稍候…" ok:YES];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *msg = nil;
        BOOL ok = NO;
        @autoreleasepool {
            NSError *e = nil;
            [fm removeItemAtPath:staging error:nil];
            [fm createDirectoryAtPath:staging withIntermediateDirectories:YES attributes:nil error:nil];

            if (isZip) {
                char errbuf[512] = {0};
                int n = daytona_extract_zip([srcPath fileSystemRepresentation],
                                            [staging fileSystemRepresentation],
                                            errbuf, sizeof errbuf);
                if (n < 1) {
                    msg = [NSString stringWithUTF8String:errbuf[0] ? errbuf : "ZIP 解压失败"];
                }
            } else {
                if (copy_dir_recursive(srcPath, staging, &e)) {
                    /* copied into staging/<source name> or into staging directly?
                     * copy_dir_recursive copies the *contents* of a directory into dst,
                     * so staging itself is the candidate root. */
                } else {
                    msg = [NSString stringWithFormat:@"复制文件失败：%@", e.localizedDescription ?: @"存储空间不足"];
                }
            }

            if (!msg) {
                ok = install_staged_game(staging, &msg);
            } else {
                [fm removeItemAtPath:staging error:nil];
            }
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (accessed) [url stopAccessingSecurityScopedResource];
            if (ok) {
                [self setImportBusyUI:YES status:@"导入完成！正在启动游戏…" ok:YES];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    g_guide_retry = 1;
                    g_guide_done = YES;
                });
            } else {
                [self setImportBusyUI:NO status:[NSString stringWithFormat:@"导入失败：%@（可重新选择）", msg] ok:NO];
            }
        });
    });
}

- (void)quitTapped
{
    g_guide_retry = 0;
    g_guide_done = YES;
    exit(0);
}

@end

static void daytona_ios_show_import_guide_main(void)
{
    UIWindowScene *scene = nil;
    UIWindow *window;
    DaytonaImportGuideController *vc;

    if (@available(iOS 13.0, *)) {
        for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
            if ([s isKindOfClass:[UIWindowScene class]]) {
                scene = (UIWindowScene *)s;
                break;
            }
        }
    }

    if (scene == nil) {
        /* The scene may still be connecting when SDL_main is forwarded;
         * give UIKit a moment before falling back to a frameless window. */
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2.0];
        while (scene == nil && [deadline timeIntervalSinceNow] > 0) {
            @autoreleasepool {
                [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                         beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
            }
            if (@available(iOS 13.0, *)) {
                for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
                    if ([s isKindOfClass:[UIWindowScene class]]) {
                        scene = (UIWindowScene *)s;
                        break;
                    }
                }
            }
        }
    }
    fprintf(stderr, "[stage] import guide window scene=%s\n", scene != nil ? "yes" : "no");

    g_guide_done = NO;
    g_guide_retry = 0;

    @try {
        if (scene != nil) {
            window = [[UIWindow alloc] initWithWindowScene:scene];
        } else {
            /* Without a connected scene -initWithFrame: alone is not a valid
             * key window on iOS 13+; never let an exception take down the
             * process before the user sees the import instructions. */
            window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
        }
        vc = [[DaytonaImportGuideController alloc] init];
        window.rootViewController = vc;
        window.windowLevel = UIWindowLevelAlert + 1.0;
        window.backgroundColor = [UIColor blackColor];
        [window makeKeyAndVisible];
        fprintf(stderr, "[stage] import guide visible\n");

        while (!g_guide_done) {
            @autoreleasepool {
                [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                         beforeDate:[NSDate distantFuture]];
            }
        }
        window.hidden = YES;
        fprintf(stderr, "[stage] import guide closed (retry=%d)\n", g_guide_retry);
    }
    @catch (NSException *e) {
        fprintf(stderr, "[stage] import guide UIKit exception: %s | %s\n",
                [[e name] UTF8String], [[e reason] UTF8String]);
        fflush(stderr);
        g_guide_done = YES;
        g_guide_retry = 0;
    }
}

int daytona_ios_show_import_guide(const char *documents_path, const char *reason)
{
    (void)documents_path;
    g_guide_reason = reason && *reason ? [[NSString alloc] initWithUTF8String:reason] : @"";
    if (g_guide_body)
        g_guide_body.text = daytona_guide_body_string();
    fprintf(stderr, "[stage] import guide requested: %s\n", reason ? reason : "(no reason)");
    if ([NSThread isMainThread]) {
        daytona_ios_show_import_guide_main();
    } else {
        dispatch_sync(dispatch_get_main_queue(), ^{
            daytona_ios_show_import_guide_main();
        });
    }
    return g_guide_retry;
}

/* ------------------------------------------------------------------------- */
/* On-screen controls (same default layout as TouchPad.java on Android)      */
/* ------------------------------------------------------------------------- */
typedef struct {
    const char *label;
    int bits;             /* 1 << DAYTONA_ACT_* */
    float x, y, size;     /* fractions of the view, like TouchPad.Control */
    int stick;
    int menu;
} DYControl;

static const DYControl k_controls[] = {
    { "",      0,                             0.16f, 0.68f, 0.34f, 1, 0 }, /* steer: D-pad or stick */
    { "GAS",   1 << DAYTONA_ACT_ACCEL,        0.86f, 0.72f, 0.24f, 0, 0 },
    { "BRK",   1 << DAYTONA_ACT_BREAK,        0.68f, 0.83f, 0.17f, 0, 0 },
    /* Bottom centre: ENTER (VK_RETURN start/confirm), a pad's Start spot. */
    { "ENTER", 1 << DAYTONA_ACT_ENTER,        0.50f, 0.88f, 0.13f, 0, 0 },
    /* Right-middle shifter: UP/DOWN are the game's gear-change keys, so
     * manual-transmission cars can shift. Same fractions as TouchPad.java. */
    { "SHIFT+", 1 << DAYTONA_ACT_UP,          0.70f, 0.40f, 0.14f, 0, 0 },
    { "SHIFT-", 1 << DAYTONA_ACT_DOWN,        0.70f, 0.59f, 0.14f, 0, 0 },
    /* Top row: V1-V4 view buttons, clear of the pedals. */
    { "V1",    1 << DAYTONA_ACT_V1,           0.65f, 0.10f, 0.11f, 0, 0 },
    { "V2",    1 << DAYTONA_ACT_V2,           0.74f, 0.10f, 0.11f, 0, 0 },
    { "V3",    1 << DAYTONA_ACT_V3,           0.83f, 0.10f, 0.11f, 0, 0 },
    { "V4",    1 << DAYTONA_ACT_V4,           0.92f, 0.10f, 0.11f, 0, 0 },
    { "MENU",  0,                             0.50f, 0.07f, 0.10f, 0, 1 },
};
enum { DY_CONTROL_COUNT = sizeof k_controls / sizeof k_controls[0], DY_STICK = 0 };

static float dy_radius(const DYControl *c, float h)
{
    return c->size * h / 2.0f;
}

static int dy_at_point(CGPoint p, CGSize sz)
{
    int best = -1;
    float best_ratio = 2.0f;
    for (int i = 0; i < DY_CONTROL_COUNT; i++) {
        const DYControl *c = &k_controls[i];
        float cx = c->x * sz.width, cy = c->y * sz.height;
        float r = dy_radius(c, sz.height);
        float reach = r * (c->stick ? 1.4f : c->menu ? 1.3f : 1.15f);
        if (reach <= 0.0f)
            continue;
        float ratio = hypotf(p.x - cx, p.y - cy) / reach;
        if (ratio <= 1.0f && ratio < best_ratio) {
            best_ratio = ratio;
            best = i;
        }
    }
    return best;
}

/* 0 = AUTO, 1 = ON, 2 = OFF (DAYTONA_TOUCH_* in src/touch_pad.h). */
static int g_touch_mode = -1;
static int touch_mode_ensure(void);
/* 0 = D-Pad, 1 = Joystick (DAYTONA_TOUCH_STEER_* in src/touch_pad.h). */
static int g_steer_mode = -1;
static int touch_steer_ensure(void);

@interface DaytonaTouchPadView : UIView
- (void)applySteer:(int)mode;
- (void)drawDpadAtX:(float)cx y:(float)cy r:(float)r width:(float)lw;
@end

@implementation DaytonaTouchPadView {
    NSMutableSet<UITouch *> *_active;
    UITouch *_stickTouch;
    int _sent;
    int _steerMode;
    float _knobX, _knobY;
    int _mode;
    BOOL _autoHidden, _menuHidden;
    UITapGestureRecognizer *_reviveTap;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _mode = touch_mode_ensure();
        _steerMode = touch_steer_ensure();
        _active = [[NSMutableSet alloc] init];
        _sent = 0;
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.multipleTouchEnabled = YES;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(releaseAll)
                                                     name:UIApplicationWillResignActiveNotification
                                                   object:nil];
    }
    return self;
}

/* Only touches that start on a control go to this view.  Every other touch
 * falls through to SDL's view below, so the game's own menus keep working. */
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    if (self.hidden || !self.userInteractionEnabled || self.alpha <= 0.01f)
        return nil;
    return dy_at_point(point, self.bounds.size) >= 0 ? self : nil;
}

- (BOOL)heldControl:(int)idx
{
    if (_stickTouch != nil && idx == DY_STICK)
        return YES;
    for (UITouch *t in _active) {
        if (t == _stickTouch)
            continue;
        if (dy_at_point([t locationInView:self], self.bounds.size) == idx)
            return YES;
    }
    return NO;
}

/* Recompute the action bitmask from the touches currently down.  A finger on
 * a direction/button can slide to another one; the stick keeps steering its
 * touch while it is held, clamped to the rim. */
- (void)updateBits
{
    CGSize sz = self.bounds.size;
    int bits = 0;

    if (_stickTouch != nil) {
        const DYControl *c = &k_controls[DY_STICK];
        float r = dy_radius(c, sz.height);
        CGPoint p = [_stickTouch locationInView:self];
        float dx = (p.x - c->x * sz.width) / r;
        float dy = (p.y - c->y * sz.height) / r;
        if (_steerMode == DAYTONA_TOUCH_STEER_DPAD) {
            /* Left/right only: the game's keyboard input has no analog
             * steering and the old stick's up/down are covered by SHIFT+/-.
             * Same split as the two drawn buttons: a 0.05r gap at centre. */
            _knobX = _knobY = 0.0f;
            if (dx <= -0.05f) bits |= 1 << DAYTONA_ACT_LEFT;
            else if (dx >= 0.05f) bits |= 1 << DAYTONA_ACT_RIGHT;
        } else {
            float len = sqrtf(dx * dx + dy * dy);
            float k = len > 1.0f ? 1.0f / len : 1.0f;
            _knobX = dx * k;
            _knobY = dy * k;
            if (len > 0.28f) {
                float a = atan2f(dy, dx);          /* 0 right, +pi/2 down */
                float s = 3.14159265358979323846f / 8.0f;
                if (a > -3 * s && a < 3 * s) bits |= 1 << DAYTONA_ACT_RIGHT;
                if (a > 5 * s || a < -5 * s) bits |= 1 << DAYTONA_ACT_LEFT;
                if (a > s && a < 7 * s) bits |= 1 << DAYTONA_ACT_DOWN;
                if (a < -s && a > -7 * s) bits |= 1 << DAYTONA_ACT_UP;
            }
        }
    }

    for (UITouch *t in _active) {
        if (t == _stickTouch)
            continue;
        int idx = dy_at_point([t locationInView:self], sz);
        if (idx >= 0 && !k_controls[idx].stick && !k_controls[idx].menu)
            bits |= k_controls[idx].bits;
    }

    if (bits != _sent) {
        _sent = bits;
        daytona_touch_set_bits(bits);
    }
    [self setNeedsDisplay];
}

- (void)releaseAll
{
    [_active removeAllObjects];
    _stickTouch = nil;
    _knobX = _knobY = 0.0f;
    _sent = 0;
    daytona_touch_set_bits(0);
    [self setNeedsDisplay];
}

/* ---- visibility mode (Touch Controls: AUTO / ON / OFF) ------------------ */

- (void)installReviveTap
{
    if (_reviveTap != nil || self.superview == nil)
        return;
    _reviveTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(reviveTapped)];
    _reviveTap.cancelsTouchesInView = NO;
    _reviveTap.delaysTouchesBegan = NO;
    _reviveTap.delaysTouchesEnded = NO;
    [self.superview addGestureRecognizer:_reviveTap];
}

- (void)removeReviveTap
{
    if (_reviveTap == nil)
        return;
    UIView *host = self.superview;
    if (host != nil)
        [host removeGestureRecognizer:_reviveTap];
    _reviveTap = nil;
}

- (void)reviveTapped
{
    if (_mode != 0 || !_autoHidden)
        return;
    _autoHidden = NO;
    [self refreshHidden];
}

- (void)refreshHidden
{
    BOOL hide = (_mode == 2) || _menuHidden || (_mode == 0 && _autoHidden);
    self.hidden = hide;
    if (_mode == 0 && _autoHidden && !_menuHidden)
        [self installReviveTap];          /* a touch brings the controls back */
    else
        [self removeReviveTap];
}

- (void)applyMode:(int)mode
{
    if (mode < 0 || mode > 2)
        mode = 0;
    _mode = mode;
    if (mode == 2) {
        [self releaseAll];
        _autoHidden = YES;
    } else if (mode == 1) {
        _autoHidden = NO;
    } else {
        _autoHidden = NO;                 /* start shown until a controller is used */
    }
    [self refreshHidden];
    [self setNeedsDisplay];
}

- (void)applySteer:(int)mode
{
    if (mode < 0 || mode > 1)
        mode = 0;
    if (_steerMode == mode)
        return;
    _steerMode = mode;
    [self releaseAll];
    [self setNeedsDisplay];
}

- (void)setMenuHidden:(int)hidden
{
    BOOL h = hidden != 0;
    if (_menuHidden == h)
        return;
    _menuHidden = h;
    if (h)
        [self releaseAll];
    [self refreshHidden];
    [self setNeedsDisplay];
}

- (void)controllerUsed
{
    if (_mode != 0 || _menuHidden || _autoHidden)
        return;
    _autoHidden = YES;
    [self releaseAll];
    [self refreshHidden];
    [self setNeedsDisplay];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
    for (UITouch *t in touches) {
        int idx = dy_at_point([t locationInView:self], self.bounds.size);
        if (idx < 0)
            continue;
        if (k_controls[idx].menu) {
            daytona_touch_request_menu();
            continue;
        }
        if (k_controls[idx].stick)
            _stickTouch = t;
        [_active addObject:t];
    }
    [self updateBits];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
    [self updateBits];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
    for (UITouch *t in touches) {
        if (t == _stickTouch) {
            _stickTouch = nil;
            _knobX = _knobY = 0.0f;
        }
        [_active removeObject:t];
    }
    [self updateBits];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
    [self touchesEnded:touches withEvent:event];
}

/* Two left/right arrow buttons in the steer control's old footprint. */
- (void)drawDpadAtX:(float)cx y:(float)cy r:(float)r width:(float)lw
{
    float hw = r * 1.2f, hh = r * 0.66f, gap = r * 0.05f, rad = hh * 0.55f;
    BOOL on[2] = {
        (_sent & (1 << DAYTONA_ACT_LEFT)) != 0,
        (_sent & (1 << DAYTONA_ACT_RIGHT)) != 0,
    };
    CGRect rects[2] = {
        CGRectMake(cx - hw, cy - hh, hw - gap, hh * 2.0f),
        CGRectMake(cx + gap, cy - hh, hw - gap, hh * 2.0f),
    };
    for (int i = 0; i < 2; i++) {
        UIBezierPath *b = [UIBezierPath bezierPathWithRoundedRect:rects[i] cornerRadius:rad];
        [[UIColor colorWithWhite:1.0f alpha:on[i] ? 0.42f : 0.25f] setFill];
        [[UIColor colorWithWhite:1.0f alpha:on[i] ? 0.95f : 0.55f] setStroke];
        b.lineWidth = lw;
        [b fill];
        [b stroke];
        float ax = CGRectGetMidX(rects[i]), t = r * 0.30f;
        float dir = i == 0 ? -1.0f : 1.0f;
        UIBezierPath *arrow = [UIBezierPath bezierPath];
        [arrow moveToPoint:CGPointMake(ax + dir * t * 0.8f, cy)];
        [arrow addLineToPoint:CGPointMake(ax - dir * t * 0.7f, cy - t)];
        [arrow addLineToPoint:CGPointMake(ax - dir * t * 0.7f, cy + t)];
        [arrow closePath];
        [[UIColor colorWithWhite:1.0f alpha:on[i] ? 1.0f : 0.8f] setFill];
        [arrow fill];
    }
}

- (void)drawRect:(CGRect)rect
{
    CGSize sz = self.bounds.size;
    float lw = fmaxf(2.0f, sz.height * 0.003f);
    (void)rect;

    for (int i = 0; i < DY_CONTROL_COUNT; i++) {
        const DYControl *c = &k_controls[i];
        float cx = c->x * sz.width, cy = c->y * sz.height;
        float r = dy_radius(c, sz.height);
        BOOL on = [self heldControl:i] != NO;

        if (c->stick && _steerMode == DAYTONA_TOUCH_STEER_DPAD) {
            [self drawDpadAtX:cx y:cy r:r width:lw];
            continue;
        }

        [[UIColor colorWithWhite:1.0f alpha:on ? 0.42f : 0.25f] setFill];
        [[UIColor colorWithWhite:1.0f alpha:on ? 0.95f : 0.55f] setStroke];
        UIBezierPath *circle = [UIBezierPath bezierPathWithOvalInRect:
            CGRectMake(cx - r, cy - r, r * 2.0f, r * 2.0f)];
        circle.lineWidth = lw;
        [circle fill];
        [circle stroke];

        if (c->stick) {
            float kx = cx + (on ? _knobX * r * 0.55f : 0.0f);
            float ky = cy + (on ? _knobY * r * 0.55f : 0.0f);
            float kr = r * 0.42f;
            [[UIColor colorWithWhite:1.0f alpha:on ? 0.65f : 0.35f] setFill];
            [[UIBezierPath bezierPathWithOvalInRect:
                CGRectMake(kx - kr, ky - kr, kr * 2.0f, kr * 2.0f)] fill];
            continue;
        }

        NSString *label = [NSString stringWithUTF8String:c->label];
        float fs = r * (label.length > 3 ? 0.44f : 0.58f);
        NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
        ps.alignment = NSTextAlignmentCenter;
        NSDictionary *attrs = @{
            NSFontAttributeName: [UIFont boldSystemFontOfSize:fs],
            NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0f alpha:on ? 1.0f : 0.85f],
            NSParagraphStyleAttributeName: ps,
        };
        CGSize ts = [label sizeWithAttributes:attrs];
        [label drawAtPoint:CGPointMake(cx - ts.width / 2.0f, cy - ts.height / 2.0f)
            withAttributes:attrs];
    }
}

@end

static __weak DaytonaTouchPadView *g_touch_pad;

static int touch_mode_ensure(void)
{
    if (g_touch_mode < 0) {
        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        if ([d objectForKey:@"daytona_touch_mode"] != nil)
            g_touch_mode = (int)[d integerForKey:@"daytona_touch_mode"];
        else
            g_touch_mode = 0;
        if (g_touch_mode < 0 || g_touch_mode > 2)
            g_touch_mode = 0;
    }
    return g_touch_mode;
}

int daytona_ios_touch_mode(void)
{
    return touch_mode_ensure();
}

void daytona_ios_touch_set_mode(int mode)
{
    if (mode < 0 || mode > 2)
        mode = 0;
    g_touch_mode = mode;
    [[NSUserDefaults standardUserDefaults] setInteger:mode forKey:@"daytona_touch_mode"];
    dispatch_async(dispatch_get_main_queue(), ^{
        [g_touch_pad applyMode:mode];
    });
}

static int touch_steer_ensure(void)
{
    if (g_steer_mode < 0) {
        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        if ([d objectForKey:@"daytona_touch_steer"] != nil)
            g_steer_mode = (int)[d integerForKey:@"daytona_touch_steer"];
        else
            g_steer_mode = 0;
        if (g_steer_mode < 0 || g_steer_mode > 1)
            g_steer_mode = 0;
    }
    return g_steer_mode;
}

int daytona_ios_touch_steer(void)
{
    return touch_steer_ensure();
}

void daytona_ios_touch_set_steer(int steer)
{
    if (steer < 0 || steer > 1)
        steer = 0;
    g_steer_mode = steer;
    [[NSUserDefaults standardUserDefaults] setInteger:steer forKey:@"daytona_touch_steer"];
    dispatch_async(dispatch_get_main_queue(), ^{
        [g_touch_pad applySteer:steer];
    });
}

void daytona_ios_touch_controller_used(void)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [g_touch_pad controllerUsed];
    });
}

/* Called by daytona_ios_menu.m while the native drawer is on screen. */
void daytona_ios_touch_set_hidden(int hidden)
{
    int h = hidden ? 1 : 0;
    if ([NSThread isMainThread]) {
        [g_touch_pad setMenuHidden:h];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [g_touch_pad setMenuHidden:h];
        });
    }
}

/* Called from src/touch_pad.c once SDL has created the game window.  Adds the
 * overlay to SDL's root view (it is hit-testable only over the controls). */
int daytona_ios_touch_attach(void)
{
    if (g_touch_pad != nil && g_touch_pad.superview != nil)
        return 1;

    UIWindow *target = nil;
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]])
            continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) {
            if (w.hidden || w.rootViewController == nil)
                continue;
            if ([w.rootViewController isKindOfClass:[DaytonaImportGuideController class]])
                continue;
            target = w;
            break;
        }
        if (target != nil)
            break;
    }
    if (target == nil)
        return 0;

    UIView *host = target.rootViewController.view;
    if (host == nil)
        return 0;

    DaytonaTouchPadView *pad = [[DaytonaTouchPadView alloc] initWithFrame:host.bounds];
    [host addSubview:pad];
    g_touch_pad = pad;
    [pad applyMode:touch_mode_ensure()];
    fprintf(stderr, "[ios] touch controls attached\n");
    return 1;
}
