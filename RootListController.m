//
//  RootListController.m
//  IOS27StatusBar 偏好设置
//
//  rootless 注意：sbreload 在 /var/jb/usr/bin，killall 仍在 /usr/bin
//

#import "RootListController.h"
#import <Preferences/PSSpecifier.h>
#import <spawn.h>
#import <unistd.h>
#import <signal.h>

@implementation RootListController

- (NSArray *)specifiers
{
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

#pragma mark - 注销

- (void)respring:(PSSpecifier *)specifier
{
    [self respringNow];
}

- (void)respringNow
{
    pid_t pid = 0;

    // 优先用 rootless 的 sbreload，失败再退回 killall
    const char *candidates[] = { "/var/jb/usr/bin/sbreload", "/usr/bin/sbreload" };
    for (int i = 0; i < 2; i++) {
        if (access(candidates[i], X_OK) == 0) {
            const char *argv[] = { "sbreload", NULL };
            if (posix_spawn(&pid, candidates[i], NULL, NULL,
                            (char *const *)argv, NULL) == 0) {
                return;
            }
        }
    }

    const char *argv[] = { "killall", "-9", "SpringBoard", NULL };
    posix_spawn(&pid, "/usr/bin/killall", NULL, NULL, (char *const *)argv, NULL);
}

@end
