//
//  Tweak.xm
//  IOS27StatusBar — 仿 iOS 27 扁平线性状态栏
//
//  iPhone SE2 (arm64e) · iOS 16.x · Dopamine rootless · ElleKit
//
//  设计原则：
//  1. 只 hook SpringBoard 里 UIStatusBar_Modern / STUIStatusBar 的布局回调，
//     不碰任何跨进程、不写私有结构体，避免安全模式。
//  2. 不加载任何第三方库，图标用系统 SF Symbols 渲染，零资源文件。
//  3. 所有改动都是幂等的（每次布局重算），设置项变更后注销即生效。
//

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <unistd.h>


#pragma mark - 私有类声明（只声明要用到的，避免引入私有头）

// ObjC++ 下 %hook 里的 self 需要确定类型，否则 id → UIView* 无法隐式转换
@interface UIStatusBar_Modern : UIView
@end

@interface STUIStatusBar : UIView
@end

@interface UIStatusBar : UIView
@end

#pragma mark - 偏好读取

static NSString *const kPrefsDomain = @"com.yourname.ios27statusbar";

static NSUserDefaults *IOS27Defaults(void)
{
    static NSUserDefaults *defaults = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        defaults = [[NSUserDefaults alloc] initWithSuiteName:kPrefsDomain];
    });
    return defaults;
}

static BOOL IOS27Bool(NSString *key, BOOL fallback)
{
    id v = [IOS27Defaults() objectForKey:key];
    return v ? [v boolValue] : fallback;
}

static double IOS27Double(NSString *key, double fallback)
{
    id v = [IOS27Defaults() objectForKey:key];
    return v ? [v doubleValue] : fallback;
}

typedef struct {
    BOOL enabled;
    BOOL hideCarrier;
    BOOL lineIcons;
    CGFloat timeScale;
    NSInteger timeWeight;
} IOS27Config;

static IOS27Config IOS27ReadConfig(void)
{
    IOS27Config c;
    c.enabled     = IOS27Bool(@"enabled", YES);
    c.hideCarrier = IOS27Bool(@"hideCarrier", YES);
    c.lineIcons   = IOS27Bool(@"lineIcons", NO);
    c.timeScale   = (CGFloat)IOS27Double(@"timeScale", 1.12);
    c.timeWeight  = (NSInteger)IOS27Double(@"timeWeight", 6);

    // 夹逼，防止用户把滑块拖到极端值导致字体异常
    if (c.timeScale < 0.90) c.timeScale = 0.90;
    if (c.timeScale > 1.60) c.timeScale = 1.60;
    if (c.timeWeight < 1)   c.timeWeight = 1;
    if (c.timeWeight > 9)   c.timeWeight = 9;
    return c;
}

// 1..9 → UIFontWeight（-0.8 UltraLight … 0.56 Heavy）
static UIFontWeight IOS27Weight(NSInteger level)
{
    static const UIFontWeight table[9] = {
        -0.8f, -0.6f, -0.4f, 0.0f, 0.23f, 0.3f, 0.4f, 0.56f, 0.62f
    };
    NSInteger idx = level - 1;
    if (idx < 0) idx = 0;
    if (idx > 8) idx = 8;
    return table[idx];
}

static UIImage *IOS27Symbol(NSString *name, CGFloat pointSize)
{
    UIImageSymbolConfiguration *cfg =
        [UIImageSymbolConfiguration configurationWithPointSize:pointSize
                                                        weight:UIImageSymbolWeightMedium];
    UIImage *img = [UIImage systemImageNamed:name withConfiguration:cfg];
    // AlwaysOriginal + tint：深浅色跟随系统 labelColor，不用自己判断模式
    return [img imageWithTintColor:[UIColor labelColor]
                    renderingMode:UIImageRenderingModeAlwaysOriginal];
}

#pragma mark - 视图处理

static void IOS27StyleLabels(UIView *root, IOS27Config cfg, BOOL isTime)
{
    for (UIView *sub in root.subviews) {
        if ([sub isKindOfClass:[UILabel class]]) {
            UILabel *label = (UILabel *)sub;
            CGFloat base = label.font.pointSize > 0 ? label.font.pointSize : 12.0f;
            CGFloat size = isTime ? base * cfg.timeScale : base;

            // SF Pro 就是系统字体，systemFontOfSize 直接拿到，无需自绘
            label.font = [UIFont systemFontOfSize:size
                                           weight:IOS27Weight(cfg.timeWeight)];
            label.textColor = [UIColor labelColor];
        } else if (sub.subviews.count) {
            IOS27StyleLabels(sub, cfg, isTime);
        }
    }
}

static void IOS27SwapIcon(UIView *root, NSString *symbolName)
{
    for (UIView *sub in root.subviews) {
        if ([sub isKindOfClass:[UIImageView class]]) {
            UIImageView *iv = (UIImageView *)sub;
            // 打标记，避免每次 layoutSubviews 反复 setImage 触发重排
            if (iv.tag != 0x2727) {
                iv.tag = 0x2727;
                iv.image = IOS27Symbol(symbolName, 13.0f);
                iv.contentMode = UIViewContentModeScaleAspectFit;
                iv.tintColor = [UIColor labelColor];
            }
        } else if (sub.subviews.count) {
            IOS27SwapIcon(sub, symbolName);
        }
    }
}

static void IOS27ResetIconTags(UIView *root)
{
    for (UIView *sub in root.subviews) {
        if (sub.tag == 0x2727) sub.tag = 0;
        if (sub.subviews.count) IOS27ResetIconTags(sub);
    }
}

static void IOS27Walk(UIView *view, IOS27Config cfg, NSUInteger depth)
{
    if (!view || depth > 10) return;   // 深度保护，状态栏层级很浅，10 层足够

    NSString *cls = NSStringFromClass(view.class);
    if (!cls) cls = @"";

    // 1) 隐藏运营商名（STUIStatusBarOperatorNameView）
    if (cfg.hideCarrier &&
        ([cls containsString:@"OperatorName"] || [cls containsString:@"Carrier"])) {
        view.hidden = YES;
    }

    // 2) 时间 / 电量百分号：加粗放大
    BOOL isTime    = [cls containsString:@"Time"];
    BOOL isBattery = [cls containsString:@"Battery"];
    if ((isTime || isBattery) && view.subviews.count) {
        IOS27StyleLabels(view, cfg, isTime);
    }

    // 3) 信号 / WiFi 换线性 SF Symbol
    if (cfg.lineIcons) {
        if ([cls containsString:@"Cellular"]) {
            IOS27SwapIcon(view, @"cellularbars");
        } else if ([cls containsString:@"WiFi"] || [cls containsString:@"Wifi"]) {
            IOS27SwapIcon(view, @"wifi");
        }
    }

    for (UIView *sub in view.subviews) {
        IOS27Walk(sub, cfg, depth + 1);
    }
}

static void IOS27Apply(UIView *bar)
{
    IOS27Config cfg = IOS27ReadConfig();
    if (!cfg.enabled || !bar) return;
    IOS27Walk(bar, cfg, 0);
}

#pragma mark - Hook

// iOS 13+ 现代状态栏：UIStatusBar_Modern 里包着 STUIStatusBar
%hook UIStatusBar_Modern

- (void)layoutSubviews
{
    %orig;
    IOS27Apply(self);
}

- (void)didMoveToWindow
{
    %orig;
    IOS27Apply(self);
}

// 深浅色切换时重建图标（tag 复位后才能重新着色）
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection
{
    %orig;
    IOS27ResetIconTags(self);
    IOS27Apply(self);
}

%end

// 真正的内部实现类，覆盖 UIStatusBar_Modern 被子类化或复用的场景
%hook STUIStatusBar

- (void)layoutSubviews
{
    %orig;
    IOS27Apply(self);
}

%end

// 老式状态栏兜底（分屏/某些系统界面会回退到它）
%hook UIStatusBar

- (void)layoutSubviews
{
    %orig;
    IOS27Apply(self);
}

%end

#pragma mark - 初始化

%ctor
{
    @autoreleasepool {
        // 先读一次，确保首帧就是对的（避免桌面启动时闪一下旧样式）
        IOS27Config cfg = IOS27ReadConfig();
        NSLog(@"[IOS27StatusBar] loaded, enabled=%d hideCarrier=%d lineIcons=%d",
              cfg.enabled, cfg.hideCarrier, cfg.lineIcons);
    }
}
