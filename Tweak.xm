//
//  Tweak.xm
//  IOS27StatusBar — 仿 iOS 27 状态栏
//  时间居左、信号 / WiFi / 电池居右、隐藏运营商名
//
//  设备：iPhone SE2 (arm64e) · iOS 16.1.1 · Dopamine rootless · ElleKit
//
//  v3.0.0 做法（不再靠固定类名找状态栏）：
//   1. 遍历 SpringBoard 的所有窗口 —— SBHomeScreenWindow、SBStatusBarReusePoolWindow
//      以及每个 UIWindowScene 的窗口，全量递归，不做类名前置过滤。
//   2. 按「内容」认状态栏：找一个文本是 HH:mm 的 UILabel（attributedText 也看），
//      它所在的、高度 10~44pt 且接近屏宽的那一层父视图，就是旧式状态栏的 item 行。
//   3. 该行里除时间以外的可见子视图就是状态栏各项（信号、5G、WiFi、电池、锁图标…），
//      按它们原来的左右顺序整体搬到右侧，时间单独搬到最左。
//   4. 位置用 transform 平移，不走 frame —— 状态栏布局管理器只写 frame，
//      不会复位 transform，所以不会被下一次刷新打回原形。
//   5. 整个流程幂等，每秒校准一次。
//

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <unistd.h>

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
    c.lineIcons   = IOS27Bool(@"lineIcons", NO);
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

#pragma mark - 基础工具

static NSString *IOS27TextOfLabel(UILabel *l)
{
    if (l.text.length) return l.text;
    if (l.attributedText.length) return l.attributedText.string;
    return nil;
}

// HH:mm / H:mm / 带 AM PM 的写法都算
static BOOL IOS27IsTimeText(NSString *s)
{
    if (s.length < 4 || s.length > 12) return NO;
    BOOL colon = ([s containsString:@":"] || [s containsString:@"："]);
    if (!colon) return NO;
    int digits = 0;
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if (c >= '0' && c <= '9') digits++;
    }
    return digits >= 3;
}

// 网络制式别当运营商名隐藏
static BOOL IOS27IsNetworkText(NSString *s)
{
    static NSArray<NSString *> *kinds = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        kinds = @[ @"5G", @"4G", @"LTE", @"3G", @"2G", @"E", @"1x", @"5G+", @"4G+" ];
    });
    for (NSString *k in kinds) {
        if ([s caseInsensitiveCompare:k] == NSOrderedSame) return YES;
    }
    if ([s containsString:@"%"] && s.length <= 6) return YES;   // 电量百分比
    return NO;
}

static BOOL IOS27IsCarrierText(NSString *s)
{
    if (s.length < 2 || s.length > 24) return NO;
    if (IOS27IsTimeText(s)) return NO;
    if (IOS27IsNetworkText(s)) return NO;
    return YES;
}

static NSArray<UIView *> *IOS27VisibleChildren(UIView *v)
{
    NSMutableArray<UIView *> *out = [NSMutableArray array];
    for (UIView *sub in v.subviews) {
        if (sub.hidden || sub.alpha < 0.05) continue;
        if (sub.frame.size.width < 2.0f || sub.frame.size.height < 2.0f) continue;
        [out addObject:sub];
    }
    return out;
}

static BOOL IOS27ContainsView(UIView *ancestor, UIView *leaf)
{
    UIView *v = leaf;
    for (int i = 0; i < 16 && v; i++) {
        if (v == ancestor) return YES;
        v = v.superview;
    }
    return NO;
}

#pragma mark - 在所有窗口里找时钟

static void IOS27Search(UIView *view, UILabel **found, NSUInteger depth)
{
    if (!view || *found || depth > 18) return;
    if ([view isKindOfClass:[UILabel class]]) {
        UILabel *l = (UILabel *)view;
        if (!l.hidden && l.alpha > 0.05 && IOS27IsTimeText(IOS27TextOfLabel(l))) {
            *found = l;
            return;
        }
    }
    for (UIView *sub in view.subviews) {
        IOS27Search(sub, found, depth + 1);
        if (*found) return;
    }
}

static NSArray<UIWindow *> *IOS27AllWindows(void)
{
    UIApplication *app = [UIApplication sharedApplication];
    NSMutableArray<UIWindow *> *wins = [NSMutableArray array];
    if (!app) return wins;

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    if (app.windows) [wins addObjectsFromArray:app.windows];
#pragma clang diagnostic pop

    for (UIScene *scene in app.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (![wins containsObject:w]) [wins addObject:w];
        }
    }
    return wins;
}

#pragma mark - 排版

static void IOS27MoveToX(UIView *v, CGFloat targetX)
{
    if (!v) return;
    v.transform = CGAffineTransformIdentity;
    CGFloat dx = targetX - v.frame.origin.x;
    if (fabs(dx) < 0.5) return;
    v.transform = CGAffineTransformMakeTranslation(dx, 0);
}

static void IOS27StyleTime(UIView *host, IOS27Config cfg)
{
    for (UIView *sub in host.subviews) {
        if ([sub isKindOfClass:[UILabel class]]) {
            UILabel *label = (UILabel *)sub;
            // 只处理纯文本；attributedText 一旦重写属性，时钟会被渲染成空白
            if (label.attributedText.length) continue;
            if (label.text.length == 0) continue;

            CGFloat base = label.font.pointSize > 0 ? label.font.pointSize : 12.0f;
            label.font = [UIFont systemFontOfSize:base * cfg.timeScale
                                           weight:IOS27Weight(cfg.timeWeight)];
            label.textColor = [UIColor labelColor];
        } else if (sub.subviews.count) {
            IOS27StyleTime(sub, cfg);
        }
    }
}

static void IOS27SwapIcons(UIView *item, NSString *cls)
{
    NSString *symbol = nil;
    if ([cls containsString:@"Signal"] || [cls containsString:@"Cellular"]) symbol = @"cellularbars";
    else if ([cls containsString:@"DataNetwork"] || [cls containsString:@"WiFi"] ||
             [cls containsString:@"Wifi"]) symbol = @"wifi";
    if (!symbol) return;

    for (UIView *sub in item.subviews) {
        if ([sub isKindOfClass:[UIImageView class]]) {
            UIImageView *iv = (UIImageView *)sub;
            if (iv.tag == 0x2727) return;
            iv.tag = 0x2727;
            iv.image = IOS27Symbol(symbol, 12.0);
            iv.contentMode = UIViewContentModeScaleAspectFit;
            iv.tintColor = [UIColor labelColor];
            return;
        }
    }
}

// 核心：找到时钟 → 推回状态栏那一行 → 时间贴左、其余项整体靠右
// 安全原则：
//   · 只隐藏「运营商文字那个 label」，绝不隐藏它所在的容器
//   · 只平移尺寸像单个图标的视图，整块容器不动
//   · attributedText 的时钟不碰，避免渲染成空白
static BOOL IOS27ApplyOnce(IOS27Config cfg)
{
    UILabel *timeLabel = nil;
    for (UIWindow *win in IOS27AllWindows()) {
        IOS27Search(win, &timeLabel, 0);
        if (timeLabel) break;
    }
    if (!timeLabel) return NO;

    CGFloat screenW = timeLabel.window ? timeLabel.window.bounds.size.width : 375.0f;

    UIView *row = nil;
    UIView *cur = timeLabel;
    for (int i = 0; i < 10 && cur; i++) {
        CGRect f = cur.frame;
        if (f.size.height >= 8.0f && f.size.height <= 44.0f &&
            f.size.width >= screenW * 0.55f) {
            row = cur;
        }
        cur = cur.superview;
    }
    if (!row) return NO;

    UIView *host = row;
    for (int i = 0; i < 4; i++) {
        NSArray<UIView *> *kids = IOS27VisibleChildren(host);
        if (kids.count == 1 && IOS27ContainsView(kids[0], timeLabel)) {
            host = kids[0];
            continue;
        }
        break;
    }

    NSArray<UIView *> *kids = IOS27VisibleChildren(host);
    if (kids.count < 2) return NO;

    CGFloat W = host.bounds.size.width;
    if (W <= 0) W = screenW;

    // 1) 隐藏运营商文字：只动 label 自己
    if (cfg.hideCarrier) {
        for (UIView *k in kids) {
            if (![k isKindOfClass:[UILabel class]]) continue;
            UILabel *l = (UILabel *)k;
            if (l == timeLabel) continue;
            if (IOS27IsCarrierText(IOS27TextOfLabel(l))) {
                l.hidden = YES;
            }
        }
        // 运营商文字可能裹在一层壳里，那层壳里只允许有一个 label，才隐藏那个 label
        for (UIView *k in kids) {
            if ([k isKindOfClass:[UILabel class]]) continue;
            if (IOS27ContainsView(k, timeLabel)) continue;
            if (k.subviews.count != 1) continue;
            UIView *only = k.subviews.firstObject;
            if (![only isKindOfClass:[UILabel class]]) continue;
            UILabel *l = (UILabel *)only;
            if (IOS27IsCarrierText(IOS27TextOfLabel(l))) l.hidden = YES;
        }
    }

    // 2) 时间贴左：优先移动「只裹着时钟」的小视图，容器太大就动 label 本身
    UIView *timeItem = nil;
    for (UIView *k in kids) {
        if (k == timeLabel) { timeItem = timeLabel; break; }
        if (IOS27ContainsView(k, timeLabel) && k.frame.size.width <= 120.0f) {
            timeItem = k;
            break;
        }
    }
    if (!timeItem) timeItem = timeLabel;

    IOS27StyleTime(timeItem, cfg);
    IOS27MoveToX(timeItem, 6.0);

    // 3) 其余图标项：只搬尺寸合理的（4 ~ 35% 屏宽），整块容器不动
    NSMutableArray<UIView *> *iconItems = [NSMutableArray array];
    for (UIView *k in kids) {
        if (k == timeItem || k.hidden) continue;
        if (IOS27ContainsView(k, timeLabel)) continue;
        CGFloat w = k.frame.size.width;
        if (w < 4.0f || w > W * 0.35f) continue;
        [iconItems addObject:k];
    }

    [iconItems sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        CGFloat ax = a.frame.origin.x, bx = b.frame.origin.x;
        if (ax < bx) return NSOrderedAscending;
        if (ax > bx) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    CGFloat right = W - 6.0;
    CGFloat gap = 3.0;
    for (UIView *item in [iconItems reverseObjectEnumerator]) {
        CGFloat w = item.frame.size.width;
        right -= w;
        IOS27MoveToX(item, right);
        right -= gap;

        if (cfg.lineIcons) {
            IOS27SwapIcons(item, NSStringFromClass(item.class));
        }
    }
    return YES;
}

static void IOS27Apply(void)
{
    IOS27Config cfg = IOS27ReadConfig();
    if (!cfg.enabled) return;
    IOS27ApplyOnce(cfg);
}

#pragma mark - 初始化

%ctor
{
    @autoreleasepool {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (![UIApplication sharedApplication]) return;
            IOS27Apply();
            NSTimer *timer = [NSTimer timerWithTimeInterval:0.8 repeats:YES block:^(NSTimer *t) {
                IOS27Apply();
            }];
            [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
        });
    }
}
