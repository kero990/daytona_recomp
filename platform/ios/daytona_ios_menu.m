/*
 * daytona_ios_menu.m - native left-drawer settings menu for iOS.
 *
 * Implements daytona_native_menu_show_ui() / daytona_native_menu_hide_ui()
 * declared in src/native_menu.h. The game thread hands us the full menu tree
 * as JSON; all sub-page navigation stays inside a UINavigationController in a
 * left drawer over the SDL root view (iOS 13+ compatible, system font so
 * Chinese / PingFang fallback is automatic).
 *
 * Leaf taps post the integer id into the SPSC ring (native_menu.c) and close
 * the drawer locally; the game loop runs chosen(id), which may re-open a key
 * capture prompt through daytona_native_menu_show_ui(). Dismissing via the
 * close button, backdrop or interactive pop back to dismiss posts EV_CLOSE via
 * daytona_native_menu_notify_closed().
 */
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#include <stdio.h>

#include "native_menu.h"

/* In daytona_ios_ui.m: hides/restores the touch controls while the menu is up. */
void daytona_ios_touch_set_hidden(int hidden);

static UIView *g_menuOverlay;
static UINavigationController *g_menuNav;

static void menu_dismiss_by_user(void)
{
    daytona_native_menu_notify_closed();
    daytona_native_menu_hide_ui();
}

/* UIControl subclass so the backdrop target/action is self-contained. */
@interface DaytonaMenuScrim : UIControl
@end
@implementation DaytonaMenuScrim
- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) [self addTarget:self action:@selector(scrimTapped) forControlEvents:UIControlEventTouchUpInside];
    return self;
}
- (void)scrimTapped { menu_dismiss_by_user(); }
@end

static BOOL menu_is_zh(void)
{
    NSString *lang = [NSLocale preferredLanguages].firstObject;
    return lang && [lang hasPrefix:@"zh"];
}

static NSString *menu_label(NSDictionary *item)
{
    if (menu_is_zh()) {
        NSString *l = item[@"l"];
        if ([l isKindOfClass:[NSString class]] && l.length > 0) return l;
    }
    NSString *label = item[@"label"];
    return [label isKindOfClass:[NSString class]] ? label : @"";
}

@interface DaytonaMenuListVC : UITableViewController
@property (nonatomic, strong) NSArray *items;
@end

@implementation DaytonaMenuListVC

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.tableView.backgroundColor = [UIColor colorWithRed:0.106f green:0.118f blue:0.149f alpha:1.0f];
    self.tableView.separatorColor = [UIColor colorWithWhite:1.0f alpha:0.12f];
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 46.0f;
    self.view.backgroundColor = self.tableView.backgroundColor;

    UIBarButtonItem *done = [[UIBarButtonItem alloc]
        initWithTitle:(menu_is_zh() ? @"完成" : @"Done")
                style:UIBarButtonItemStyleDone
               target:self
               action:@selector(doneTapped)];
    self.navigationItem.rightBarButtonItem = done;
    self.navigationItem.backBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:(menu_is_zh() ? @"返回" : @"Back")
                                         style:UIBarButtonItemStylePlain
                                        target:nil
                                         action:nil];
}

- (void)doneTapped
{
    menu_dismiss_by_user();
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    (void)tableView; (void)section;
    return (NSInteger)self.items.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    static NSString *cid = @"daytona.menu.row";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cid];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1
                                     reuseIdentifier:cid];
        cell.backgroundColor = [UIColor clearColor];
        cell.textLabel.textColor = [UIColor whiteColor];
        cell.textLabel.font = [UIFont systemFontOfSize:16.0f];
        cell.textLabel.numberOfLines = 2;
        cell.detailTextLabel.textColor = [UIColor colorWithWhite:0.62f alpha:1.0f];
        cell.detailTextLabel.font = [UIFont systemFontOfSize:13.0f];
        cell.tintColor = [UIColor colorWithRed:0.39f green:0.71f blue:0.96f alpha:1.0f];
        UIView *sel = [[UIView alloc] init];
        sel.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.12f];
        cell.selectedBackgroundView = sel;
    }
    NSDictionary *item = self.items[indexPath.row];
    cell.textLabel.text = menu_label(item);
    NSString *hint = item[@"h"];
    cell.detailTextLabel.text = [hint isKindOfClass:[NSString class]] ? hint : @"";

    NSArray *sub = item[@"sub"];
    if ([sub isKindOfClass:[NSArray class]]) {
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else if ([item[@"c"] intValue] == 1) {
        cell.accessoryType = UITableViewCellAccessoryCheckmark;
    } else {
        cell.accessoryType = UITableViewCellAccessoryNone;
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *item = self.items[indexPath.row];
    NSArray *sub = item[@"sub"];
    if ([sub isKindOfClass:[NSArray class]] && sub.count > 0) {
        DaytonaMenuListVC *next = [[DaytonaMenuListVC alloc] initWithStyle:UITableViewStylePlain];
        next.items = sub;
        next.title = menu_label(item);
        [self.navigationController pushViewController:next animated:YES];
        return;
    }
    int id_ = [item[@"id"] intValue];
    if (id_ > 0) {
        daytona_native_menu_hide_ui();
        daytona_native_menu_post_choose(id_);
    }
}

@end

static UIView *find_sdl_host_view(void)
{
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) {
            if (w.hidden || w.rootViewController == nil) continue;
            NSString *cls = NSStringFromClass([w.rootViewController class]);
            if ([cls containsString:@"DaytonaImportGuide"]) continue;
            /* SDL2's view controller is SDLViewController on iOS. */
            UIView *v = w.rootViewController.view;
            if (v) return v;
        }
    }
    return nil;
}

static void remove_nav_from_parent(void)
{
    UINavigationController *nav = g_menuNav;
    if (nav.parentViewController) {
        [nav willMoveToParentViewController:nil];
        [nav.view removeFromSuperview];
        [nav removeFromParentViewController];
    }
}

static void menu_show_on_main(NSArray *items)
{
    if (g_menuOverlay && g_menuNav) {
        /* Re-open (e.g. key-capture prompt): reset stack to the new root. */
        DaytonaMenuListVC *vc = [[DaytonaMenuListVC alloc] initWithStyle:UITableViewStylePlain];
        vc.items = items;
        vc.title = (items.count == 1 && [items[0][@"l"] length] > 0)
                   ? menu_label(items[0]) : (menu_is_zh() ? @"设置" : @"Settings");
        g_menuNav.viewControllers = @[ vc ];
        [g_menuOverlay.superview bringSubviewToFront:g_menuOverlay];
        return;
    }

    UIView *host = find_sdl_host_view();
    if (!host || ![host.nextResponder isKindOfClass:[UIViewController class]]) {
        fprintf(stderr, "[ios menu] no SDL host view controller to attach drawer\n");
        return;
    }
    UIViewController *hostVC = (UIViewController *)host.nextResponder;

    UIView *overlay = [[UIView alloc] initWithFrame:host.bounds];
    overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    overlay.backgroundColor = [UIColor colorWithWhite:0.0f alpha:0.6f];

    DaytonaMenuScrim *scrim = [[DaytonaMenuScrim alloc] initWithFrame:overlay.bounds];
    scrim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [overlay addSubview:scrim];

    /* Drawer container holding a child UINavigationController. */
    UIView *drawer = [[UIView alloc] init];
    drawer.translatesAutoresizingMaskIntoConstraints = NO;
    drawer.backgroundColor = [UIColor colorWithRed:0.106f green:0.118f blue:0.149f alpha:1.0f];
    drawer.clipsToBounds = YES;
    [overlay addSubview:drawer];

    DaytonaMenuListVC *root = [[DaytonaMenuListVC alloc] initWithStyle:UITableViewStylePlain];
    root.items = items;
    root.title = (items.count == 1 && [items[0][@"l"] length] > 0)
                 ? menu_label(items[0]) : (menu_is_zh() ? @"设置" : @"Settings");

    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:root];
    nav.navigationBar.translatesAutoresizingMaskIntoConstraints = NO;
    if (@available(iOS 13.0, *)) {
        UINavigationBarAppearance *ap = [[UINavigationBarAppearance alloc] init];
        [ap configureWithOpaqueBackground];
        ap.backgroundColor = [UIColor colorWithRed:0.106f green:0.118f blue:0.149f alpha:1.0f];
        ap.titleTextAttributes = @{ NSForegroundColorAttributeName: [UIColor whiteColor] };
        nav.navigationBar.standardAppearance = ap;
        nav.navigationBar.scrollEdgeAppearance = ap;
        nav.navigationBar.tintColor = [UIColor colorWithRed:0.39f green:0.71f blue:0.96f alpha:1.0f];
    } else {
        nav.navigationBar.barTintColor = [UIColor colorWithRed:0.106f green:0.118f blue:0.149f alpha:1.0f];
        nav.navigationBar.tintColor = [UIColor colorWithRed:0.39f green:0.71f blue:0.96f alpha:1.0f];
        nav.navigationBar.titleTextAttributes = @{ NSForegroundColorAttributeName: [UIColor whiteColor] };
    }

    [hostVC addChildViewController:nav];
    nav.view.translatesAutoresizingMaskIntoConstraints = NO;
    [drawer addSubview:nav.view];
    [nav didMoveToParentViewController:hostVC];

    CGFloat sw = host.bounds.size.width;
    CGFloat dw = MIN(340.0f, MAX(260.0f, sw * 0.38f));
    [NSLayoutConstraint activateConstraints:@[
        [drawer.leadingAnchor constraintEqualToAnchor:overlay.leadingAnchor],
        [drawer.topAnchor constraintEqualToAnchor:overlay.topAnchor],
        [drawer.bottomAnchor constraintEqualToAnchor:overlay.bottomAnchor],
        [drawer.widthAnchor constraintEqualToConstant:dw],
        [nav.view.leadingAnchor constraintEqualToAnchor:drawer.leadingAnchor],
        [nav.view.trailingAnchor constraintEqualToAnchor:drawer.trailingAnchor],
        [nav.view.topAnchor constraintEqualToAnchor:drawer.topAnchor],
        [nav.view.bottomAnchor constraintEqualToAnchor:drawer.bottomAnchor],
    ]];

    [host addSubview:overlay];
    g_menuOverlay = overlay;
    g_menuNav = nav;

    daytona_ios_touch_set_hidden(1);
    fprintf(stderr, "[ios menu] drawer shown (%lu root items)\n", (unsigned long)items.count);
}

void daytona_native_menu_show_ui(const char *json)
{
    @autoreleasepool {
        NSString *s = json ? [[NSString alloc] initWithUTF8String:json] : nil;
        if (!s) return;
        NSData *data = [s dataUsingEncoding:NSUTF8StringEncoding];
        NSArray *rawItems = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![rawItems isKindOfClass:[NSArray class]]) {
            fprintf(stderr, "[ios menu] invalid menu JSON\n");
            return;
        }
        /* UITableView draws its own hairline separators: drop {"sep":1} rows. */
        NSMutableArray *items = [NSMutableArray arrayWithCapacity:rawItems.count];
        for (id obj in rawItems) {
            if ([obj isKindOfClass:[NSDictionary class]] && ![obj[@"sep"] intValue])
                [items addObject:obj];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            menu_show_on_main(items);
        });
    }
}

void daytona_native_menu_hide_ui(void)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *ov = g_menuOverlay;
        remove_nav_from_parent();
        g_menuOverlay = nil;
        g_menuNav = nil;
        [ov removeFromSuperview];
        daytona_ios_touch_set_hidden(0);
        fprintf(stderr, "[ios menu] drawer hidden\n");
    });
}
