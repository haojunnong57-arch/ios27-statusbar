//
//  Tweak.xm
//  IOS27StatusBar — 仿 iOS 27 状态栏：时间居左、信号/WiFi/电池居右、隐藏运营商
//
//  iPhone SE2 (arm64e) · iOS 16.1.1 · Dopamine rootless · ElleKit
//
//  v1.0.2 设计（回应「装上了但没效果」）：
//   1. 不再只靠类名猜测。时间/电量/运营商这些「文字」直接按 UILabel 的文本识别，
//      类名只用来区分 信号 / WiFi / 电池 这些图标项。
//   2. 只要拿到状态栏容器，就把各项的 frame 重新摆一遍（时间贴左、电池贴右、
//      WiFi 和信号在电池左边依次排），不依赖任何私有布局管理器。
//   3. 0.5 秒兜底扫描所有窗口，hook 没被调用也一定会刷到。
//   4. 线性图标默认开启 —— 装完注销后信号/WiFi 会立刻变成 SF Symbols 线性图标，
//      一眼就能确认插件是否真的加载了。
//

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <unistd.h>

#pragma mark - 私有类声明（ObjC++ 下 %hook 里的 self 需要具体类型）

@interface UIStatusBar_Modern : UIView
@end

#pragma mark - 偏好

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
    NSNumber *v = [IOS27Defaults() objectForKey:key];
    return v ? [v boolValue] : fallback;
}

static double IOS27Double(NSString *key, double fallback)
{
    NSNumber *v = [IOS27Defaults() objectForKey:key];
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
    c.lineIcons   = IOS27Bool(@"lineIcons", YES);   // 默认开：注销后立刻能看见变化
    c.timeScale   = (CGFloat)IOS27Double(@"timeScale", 1.30);
    c.timeWeight  = (NSInteger)IOS27Double(@"timeWeight", 7);

    if (c.timeScale < 0.90) c.timeScale = 0.90;
    if (c.timeScale > 1.60) c.timeScale = 1.60;
    if (c.timeWeight < 1)   c.timeWeight = 1;
    if (c.timeWeight > 9)   c.timeWeight = 9;
    return c;
}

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
                                                        weight:UIImageSymbolWeightSemibold];
    UIImage *img = [UIImage systemImageNamed:name withConfiguration:cfg];
    return [img imageWithTintColor:[UIColor labelColor]
                    renderingMode:UIImageRenderingModeAlwaysOriginal];
}

#pragma mark - 视图收集

static void IOS27Collect(UIView *view, NSMutableArray<UIView *> *out, NSUInteger depth)
{
    if (!view || depth > 14) return;
    [out addObject:view];
    for (UIView *sub in view.subviews) {
        IOS27Collect(sub, out, depth + 1);
    }
}

static BOOL IOS27ClassContains(UIView *v, NSString *token)
{
    NSString *cls = NSStringFromClass(v.class);
    return (cls && [cls containsString:token]);
}

static BOOL IOS27ClassContainsAny(UIView *v, NSArray<NSString *> *tokens)
{
    NSString *cls = NSStringFromClass(v.class);
    if (!cls) return NO;
    for (NSString *t in tokens) {
        if ([cls containsString:t]) return YES;
    }
    return NO;
}

// 从某个 label 往上找到「状态栏项」视图：即归属状态栏的直接子视图
static UIView *IOS27ItemViewFor(UIView *leaf, UIView *root)
{
    UIView *v = leaf;
    for (int i = 0; i < 6; i++) {
        UIView *p = v.superview;
        if (!p) return v;
        if (p == root) return v;
        if (IOS27ClassContains(p, @"StatusBar")) return v;
        v = p;
    }
    return v;
}

#pragma mark - 文本判定

static BOOL IOS27IsTimeText(NSString *s)
{
    if (s.length < 3 || s.length > 8) return NO;
    if (![s containsString:@":"] && ![s containsString:@"："]) return NO;
    BOOL hasDigit = NO;
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if (c >= '0' && c <= '9') { hasDigit = YES; break; }
    }
    return hasDigit;
}

static BOOL IOS27IsPercentText(NSString *s)
{
    if (s.length < 2 || s.length > 6) return NO;
    return [s containsString:@"%"];
}

static BOOL IOS27IsCarrierLikeText(NSString *s)
{
    if (s.length == 0 || s.length > 24) return NO;
    if (IOS27IsTimeText(s) || IOS27IsPercentText(s)) return NO;
    return YES;
}

#pragma mark - 字体 / 图标

static void IOS27StyleTimeLabels(UIView *root, IOS27Config cfg)
{
    for (UIView *sub in root.subviews) {
        if ([sub isKindOfClass:[UILabel class]]) {
            UILabel *label = (UILabel *)sub;
            CGFloat base = label.font.pointSize > 0 ? label.font.pointSize : 12.0f;
            label.font = [UIFont systemFontOfSize:base * cfg.timeScale
                                           weight:IOS27Weight(cfg.timeWeight)];
            label.textColor = [UIColor labelColor];
        } else if (sub.subviews.count) {
            IOS27StyleTimeLabels(sub, cfg);
        }
    }
}

static void IOS27SwapIcon(UIView *root, NSString *symbolName, CGFloat size)
{
    for (UIView *sub in root.subviews) {
        if ([sub isKindOfClass:[UIImageView class]]) {
            UIImageView *iv = (UIImageView *)sub;
            if (iv.tag != 0x2727) {
                iv.tag = 0x2727;
                iv.image = IOS27Symbol(symbolName, size);
                iv.contentMode = UIViewContentModeScaleAspectFit;
                iv.tintColor = [UIColor labelColor];
            }
        } else if (sub.subviews.count) {
            IOS27SwapIcon(sub, symbolName, size);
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

#pragma mark - 核心：重排状态栏

static void IOS27Relayout(UIView *bar, IOS27Config cfg)
{
    if (!bar) return;

    CGRect bb = bar.bounds;
    CGFloat W = bb.size.width, H = bb.size.height;
    if (W < 200 || H < 8 || H > 80) return;   // 不是状态栏就别乱动

    NSMutableArray<UIView *> *all = [NSMutableArray array];
    IOS27Collect(bar, all, 0);

    UILabel *timeLabel = nil;
    UILabel *pctLabel  = nil;
    NSMutableArray<UILabel *> *otherLabels = [NSMutableArray array];
    UIView *sigItem = nil, *wifiItem = nil, *battItem = nil;

    for (UIView *v in all) {
        if (v == bar) continue;
        if ([v isKindOfClass:[UILabel class]]) {
            UILabel *l = (UILabel *)v;
            NSString *t = l.text;
            if (t.length) {
                if (!timeLabel && IOS27IsTimeText(t)) {
                    timeLabel = l;
                } else if (!pctLabel && IOS27IsPercentText(t)) {
                    pctLabel = l;
                } else if (IOS27IsCarrierLikeText(t)) {
                    [otherLabels addObject:l];
                }
            }
        }
        if (!sigItem && IOS27ClassContainsAny(v, @[ @"SignalStrength", @"CellularSignal" ])) sigItem = v;
        if (!wifiItem && IOS27ClassContainsAny(v, @[ @"DataNetwork", @"WiFi", @"Wifi" ])) wifiItem = v;
        if (!battItem && IOS27ClassContainsAny(v, @[ @"Battery" ])) battItem = v;
    }

    UIWindow *win = bar.window;
    BOOL isLandscape = (win && (win.bounds.size.width > win.bounds.size.height));

    CGFloat midY = H / 2.0;
    CGFloat pad  = 6.0;
    CGFloat gap  = 3.0;

    // ---------- 时间：贴左 + 加粗放大 ----------
    UIView *timeItem = timeLabel ? IOS27ItemViewFor(timeLabel, bar) : nil;
    if (timeItem && timeItem != bar) {
        IOS27StyleTimeLabels(timeItem, cfg);
        CGRect f = timeItem.frame;
        if (f.origin.x > pad + 0.5 || f.size.width <= 0) {
            f.origin.x = pad;
        }
        f.origin.y = midY - f.size.height / 2.0;
        timeItem.frame = f;
    } else if (timeLabel) {
        IOS27StyleTimeLabels(bar, cfg);
    }

    // ---------- 运营商：整项隐藏 ----------
    if (cfg.hideCarrier) {
        for (UILabel *l in otherLabels) {
            UIView *item = IOS27ItemViewFor(l, bar);
            if (item && item != bar && item != timeItem) {
                item.hidden = YES;
            } else {
                l.hidden = YES;
            }
        }
    }

    // ---------- 右侧：电池 → WiFi → 信号 ----------
    CGFloat right = W - pad;
    if (battItem && battItem != bar) {
        CGRect f = battItem.frame;
        if (f.size.width > 0 && f.size.width < W * 0.6) {
            f.origin.x = right - f.size.width;
            f.origin.y = midY - f.size.height / 2.0;
            battItem.frame = f;
            right = f.origin.x - gap;
        }
    }
    if (pctLabel && !battItem) {
        UIView *item = IOS27ItemViewFor(pctLabel, bar);
        CGRect f = item.frame;
        f.origin.x = right - f.size.width;
        f.origin.y = midY - f.size.height / 2.0;
        item.frame = f;
        right = f.origin.x - gap;
    }

    NSMutableArray<UIView *> *rightItems = [NSMutableArray array];
    if (wifiItem && wifiItem != bar && wifiItem != battItem) [rightItems addObject:wifiItem];
    if (sigItem && sigItem != bar && sigItem != battItem && sigItem != wifiItem) [rightItems addObject:sigItem];

    for (UIView *item in rightItems) {
        CGRect f = item.frame;
        if (f.size.width <= 0 || f.size.width > W * 0.6) continue;
        f.origin.x = right - f.size.width;
        f.origin.y = midY - f.size.height / 2.0;
        item.frame = f;
        right = f.origin.x - gap;
    }

    // ---------- 线性图标 ----------
    if (cfg.lineIcons) {
        if (sigItem)  IOS27SwapIcon(sigItem, @"cellularbars", isLandscape ? 11.0 : 12.0);
        if (wifiItem) IOS27SwapIcon(wifiItem, @"wifi", isLandscape ? 11.0 : 12.0);
    }
}

#pragma mark - 找状态栏容器

static BOOL IOS27IsStatusBarRoot(UIView *v, UIWindow *win)
{
    if (!v || v == win) return NO;
    NSString *cls = NSStringFromClass(v.class);
    if (!cls) return NO;
    if ([cls containsString:@"ItemView"]) return NO;
    if ([cls containsString:@"Controller"]) return NO;
    if ([cls containsString:@"StatusBar"] == NO) return NO;

    CGRect f = [v convertRect:v.bounds toView:win];
    if (f.size.width < win.bounds.size.width * 0.7) return NO;
    if (f.size.height < 8 || f.size.height > 80) return NO;
    if (f.origin.y > 80) return NO;
    return YES;
}

static void IOS27ApplyToStatusBars(void)
{
    IOS27Config cfg = IOS27ReadConfig();
    if (!cfg.enabled) return;

    UIApplication *app = [UIApplication sharedApplication];
    if (!app) return;

    NSMutableArray<UIWindow *> *wins = [NSMutableArray array];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    if (app.windows) [wins addObjectsFromArray:app.windows];
#pragma clang diagnostic pop
    for (UIScene *scene in app.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        for (UIWindow *w in ws.windows) {
            if (![wins containsObject:w]) [wins addObject:w];
        }
    }

    for (UIWindow *win in wins) {
        NSMutableArray<UIView *> *all = [NSMutableArray array];
        IOS27Collect(win, all, 0);
        for (UIView *v in all) {
            if (IOS27IsStatusBarRoot(v, win)) {
                IOS27Relayout(v, cfg);
                break;
            }
        }
    }
}

static void IOS27Apply(UIView *bar)
{
    IOS27Config cfg = IOS27ReadConfig();
    if (!cfg.enabled || !bar) return;
    IOS27Relayout(bar, cfg);
}

#pragma mark - Hook（只 hook 确定存在的类，其余交给定时器）

%hook UIStatusBar_Modern
- (void)layoutSubviews { %orig; IOS27Apply(self); }
- (void)didMoveToWindow { %orig; IOS27Apply(self); }
- (void)traitCollectionDidChange:(UITraitCollection *)prev
{
    %orig;
    IOS27ResetIconTags(self);
    IOS27Apply(self);
}
%end

#pragma mark - 初始化

%ctor
{
    @autoreleasepool {
        IOS27Config cfg = IOS27ReadConfig();
        NSLog(@"[IOS27StatusBar] v1.0.2 loaded enabled=%d hideCarrier=%d lineIcons=%d scale=%.2f",
              cfg.enabled, cfg.hideCarrier, cfg.lineIcons, cfg.timeScale);

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (![UIApplication sharedApplication]) return;
            NSTimer *timer = [NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
                IOS27ApplyToStatusBars();
            }];
            [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
        });
    }
}
