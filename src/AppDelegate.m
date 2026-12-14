/*
 * MusicImporter - Application Delegate
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import "AppDelegate.h"
#import "ViewController.h"
#if MI_FILES_ONLY
#import "MIFileHistoryViewController.h"
#endif

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    (void)application;
    (void)launchOptions;
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    ViewController *rootVC = [[ViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:rootVC];
    nav.navigationBar.prefersLargeTitles = YES;
#if MI_FILES_ONLY
    nav.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"曲リスト" image:[UIImage systemImageNamed:@"music.note.list"] tag:0];
    MIFileHistoryViewController *history = [[MIFileHistoryViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    UINavigationController *historyNav = [[UINavigationController alloc] initWithRootViewController:history];
    historyNav.navigationBar.prefersLargeTitles = YES;
    historyNav.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"履歴" image:[UIImage systemImageNamed:@"clock"] tag:1];
    UITabBarController *tabs = [[UITabBarController alloc] init];
    tabs.viewControllers = @[nav, historyNav];
    self.window.tintColor = UIColor.systemIndigoColor;
    self.window.rootViewController = tabs;
#else
    self.window.rootViewController = nav;
#endif
    [self.window makeKeyAndVisible];
    return YES;
}

- (UIInterfaceOrientationMask)application:(UIApplication *)application supportedInterfaceOrientationsForWindow:(UIWindow *)window {
    (void)application;
    (void)window;
    return UIInterfaceOrientationMaskAllButUpsideDown;
}

@end
