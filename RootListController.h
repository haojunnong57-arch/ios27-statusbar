//
//  RootListController.h
//  IOS27StatusBar 偏好设置
//
//  头文件用 Theos vendored 的 Preferences（$THEOS/vendor/include/Preferences），
//  只有框架二进制不参与链接（Makefile 里 -undefined dynamic_lookup），
//  运行时由 Settings 进程已加载的 Preferences 提供实现。
//

#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>

@interface RootListController : PSListController
@end
