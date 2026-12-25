/*
 * daytona_ios_ui.m - native UIKit helpers for the iOS build.
 *
 *  - daytona_ios_log_init(): redirect stderr to Documents/daytona.log so the
 *    launcher diagnostics are readable on a device without Xcode.
 *  - daytona_ios_show_import_guide(): in-app screen with the steps for copying
 *    the original game files into the app's Documents folder (visible in the
 *    Files app / Finder file sharing) and a "re-check" button.  The app bundle
 *    ships no game data (see src/platform.c).
 *  - DaytonaTouchPadView: the on-screen controls (left stick + GAS/BRK + V1-V4
 *    + MENU), matching TouchPad.java on Android.  Touches call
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

@interface DaytonaImportGuideController : UIViewController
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
    body.font = [UIFont systemFontOfSize:16.0];
    body.textContainerInset = UIEdgeInsetsMake(0.0, 0.0, 0.0, 0.0);
    NSString *detail = @"";
    if (g_guide_reason != nil && g_guide_reason.length > 0) {
        detail = [NSString stringWithFormat:@"\n\n⚠️ 当前检测到的问题：%@\n", g_guide_reason];
    }
    body.text = [NSString stringWithFormat:@"%@%@",
        detail,
        @"本应用不包含游戏本体，需要你把原版游戏文件拷贝到本应用的文件夹中。\n\n"
         "方法一：在 iPhone / iPad 上操作\n"
         "1. 打开“文件”App，点“浏览”。\n"
         "2. 在“我的 iPhone”（或“我的 iPad”）里找到“Daytona”文件夹并进入。\n"
         "3. 把原版游戏目录里的 DAYTONA.EXE、RES_USA.DLL 以及同目录的全部数据文件"
         "（*.BIN、*.BMP、*.FNT、DAYTONA.INI、DAYTONA.DAT 等）一起拷贝进去。\n"
         "   （直接放在 Daytona 文件夹里，或新建一个子文件夹把这些文件一起放进去都可以。）\n"
         "4. CD 音乐可选：把转成 WAV 的音轨放进游戏目录下的 cdda 子文件夹。\n\n"
         "方法二：用电脑拷贝\n"
         "• macOS：用数据线连接设备，在“访达”侧边栏选择设备 →“文件”→ Daytona，"
         "把游戏文件拖进去。\n"
         "• Windows：打开 iTunes → 设备 →“文件共享”→ Daytona，把游戏文件复制进去。\n\n"
         "拷贝完成后回到这里，点“重新检查”即可开始游戏。"
         "\n\n如果还没有准备好游戏文件，可从你自己合法持有的原版 Windows 安装目录复制。"];
    body.translatesAutoresizingMaskIntoConstraints = NO;

    UIButton *filesBtn = [self buttonWithTitle:@"打开“文件”App"
                                       action:@selector(filesTapped)
                                      primary:NO];
    UIButton *retryBtn = [self buttonWithTitle:@"重新检查"
                                       action:@selector(retryTapped)
                                      primary:YES];
    UIButton *quitBtn = [self buttonWithTitle:@"退出"
                                       action:@selector(quitTapped)
                                      primary:NO];

    UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[filesBtn, retryBtn, quitBtn]];
    buttons.axis = UILayoutConstraintAxisHorizontal;
    buttons.spacing = 12.0;
    buttons.distribution = UIStackViewDistributionFillEqually;
    buttons.translatesAutoresizingMaskIntoConstraints = NO;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[title, body, buttons]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 14.0;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:12.0],
        [stack.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-12.0],
        [stack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:28.0],
        [stack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-28.0],
        [title.heightAnchor constraintGreaterThanOrEqualToConstant:32.0],
        [buttons.heightAnchor constraintEqualToConstant:46.0],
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
    g_guide_retry = 1;
    g_guide_done = YES;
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
    { "",     0,                              0.16f, 0.68f, 0.34f, 1, 0 }, /* stick */
    { "GAS",  1 << DAYTONA_ACT_ACCEL,         0.86f, 0.72f, 0.24f, 0, 0 },
    { "BRK",  1 << DAYTONA_ACT_BREAK,         0.68f, 0.83f, 0.17f, 0, 0 },
    { "V1",   1 << DAYTONA_ACT_V1,            0.70f, 0.40f, 0.12f, 0, 0 },
    { "V2",   1 << DAYTONA_ACT_V2,            0.81f, 0.40f, 0.12f, 0, 0 },
    { "V3",   1 << DAYTONA_ACT_V3,            0.91f, 0.40f, 0.12f, 0, 0 },
    { "V4",   1 << DAYTONA_ACT_V4,            0.91f, 0.56f, 0.12f, 0, 0 },
    { "MENU", 0,                              0.50f, 0.07f, 0.10f, 0, 1 },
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

@interface DaytonaTouchPadView : UIView
@end

@implementation DaytonaTouchPadView {
    NSMutableSet<UITouch *> *_active;
    UITouch *_stickTouch;
    int _sent;
    float _knobX, _knobY;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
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
    fprintf(stderr, "[ios] touch controls attached\n");
    return 1;
}
