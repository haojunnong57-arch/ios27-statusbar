//
//  RootListController.h
//  IOS27StatusBar 偏好设置
//
//  说明：SDK 里没有 Preferences.framework 的 stub（私有框架），
//  这里自声明 PSListController，运行时由 Settings 进程已加载的
//  Preferences 框架提供实现，链接阶段用 -undefined dynamic_lookup 放行。
//

#import <UIKit/UIKit.h>

@interface PSSpecifier : NSObject
@end

@interface PSListController : UIViewController
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
- (NSArray *)specifiers;
- (void)setSpecifiers:(NSArray *)specifiers;
@end

@interface RootListController : PSListController
@property (nonatomic, strong) NSArray *cachedSpecifiers;
@end
