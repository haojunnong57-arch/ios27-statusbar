//
//  Tweak.xm
//  IOS27StatusBar — 仿 iOS 27 状态栏：时间居左、信号/WiFi/电池居右、隐藏运营商
//
//  iPhone SE2 (arm64e) · iOS 16.1.1 · Dopamine rootless · ElleKit
//
//  v1.0.3 关键修正（回应「只有隐藏运营商生效」）：
//   1. 时钟用的是 attributedText，label.text 是 nil → 之前根本认不出时间。
//      现在同时看 text 和 attributedText.string。
//   2. 状态栏的布局管理器每次刷新都会把 frame 写回去，直接改 frame 会被覆盖。
//      改成用 transform 平移 —— layout 改 frame 不会复位 transform，位置就稳了。
//   3. 运营商名隐藏逻辑保留（已确认生效）。
//

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <unistd.h>

@interface UIStatusBar_Modern : UIView
@end

@interface UIStatusBar : UIView
@end

@interface UIStatusBarForegroundView : UIView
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
    c.lineIcons   = IOS27Bool(@"lineIcons", YES);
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

#pragma mark - 工具

static void IOS27Collect(UIView *view, NSMutableArray<UIView *> *out, NSUInteger depth)
{
    if (!view || depth > 14) return;
    [out addObject:view];
    for (UIView *sub in view.subviews) {
        IOS27Collect(sub, out, depth + 1);
    }
}

// 文字：普通 text 或 attributedText 都要能读到（时钟是后者）
static NSString *IOS27TextOfLabel(UILabel *l)
{
    if (l.text.length) return l.text;
    if (l.attributedText.length) return l.attributedText.string;
    return nil;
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

static BOOL IOS27IsTimeText(NSString *s)
{
    if (s.length < 3 || s.length > 10) return NO;
    if (![s containsString:@":"] && ![s containsString:@"："]) return NO;
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if (c >= '0' && c <= '9') return YES;
    }
    return NO;
}

static BOOL IOS27IsPercentText(NSString *s)
{
    return (s.length >= 2 && s.length <= 6 && [s containsString:@"%"]);
}

static BOOL IOS27IsCarrierLikeText(NSString *s)
{
    if (s.length == 0 || s.length > 24) return NO;
    if (IOS27IsTimeText(s) || IOS27IsPercentText(s)) return NO;
    return YES;
}

static void IOS27StyleTimeLabels(UIView *root, IOS27Config cfg)
{
    for (UIView *sub in root.subviews) {
        if ([sub isKindOfClass:[UILabel class]]) {
            UILabel *label = (UILabel *)sub;
            CGFloat base = label.font.pointSize > 0 ? label.font.pointSize : 12.0f;
            UIFont *f = [UIFont systemFontOfSize:base * cfg.timeScale
                                          weight:IOS27Weight(cfg.timeWeight)];
            label.font = f;
            label.textColor = [UIColor labelColor];
            if (label.attributedText.length) {
                // 带属性的文字：整体换字体，保留段内属性无关紧要
                NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
                ps.alignment = label.textAlignment;
                label.attributedText = [[NSAttributedString alloc]
                    initWithString:label.attributedText.string
                        attributes:@{ NSFontAttributeName: f,
                                      NSForegroundColorAttributeName: [UIColor labelColor],
                                      NSParagraphStyleAttributeName: ps }];
            }
        } else if (sub.subviews.count) {
            IOS27StyleTimeLabels(sub, cfg);
        }
    }
}

// 平移（不是改 frame）：布局管理器只写 frame，不会复位 transform
static void IOS27MoveToX(UIView *v, CGFloat targetX)
{
    if (!v) return;
    v.transform = CGAffineTransformIdentity;
    CGRect f = v.frame;
    CGFloat dx = targetX - f.origin.x;
    if (fabs(dx) < 0.5) return;
    v.transform = CGAffineTransformMakeTranslation(dx, 0);
}

#pragma mark - 核心重排

static void IOS27Relayout(UIView *bar, IOS27Config cfg)
{
    if (!bar) return;

    CGRect bb = bar.bounds;
    CGFloat W = bb.size.width, H = bb.size.height;
    if (W < 200 || H < 8 || H > 80) return;

    NSMutableArray<UIView *> *all = [NSMutableArray array];
    IOS27Collect(bar, all, 0);

    UILabel *timeLabel = nil;
    NSMutableArray<UILabel *> *carrierLabels = [NSMutableArray array];
    UIView *sigItem = nil, *wifiItem = nil, *battItem = nil;

    for (UIView *v in all) {
        if (v == bar) continue;
        if ([v isKindOfClass:[UILabel class]]) {
            UILabel *l = (UILabel *)v;
            NSString *t = IOS27TextOfLabel(l);
            if (t.length) {
                if (!timeLabel && IOS27IsTimeText(t)) {
                    timeLabel = l;
                } else if (IOS27IsCarrierLikeText(t)) {
                    [carrierLabels addObject:l];
                }
            }
        }
        if (!sigItem && IOS27ClassContainsAny(v, @[ @"SignalStrength", @"CellularSignal" ])) sigItem = v;
        if (!wifiItem && IOS27ClassContainsAny(v, @[ @"DataNetwork", @"WiFi", @"Wifi" ])) wifiItem = v;
        if (!battItem && IOS27ClassContainsAny(v, @[ @"Battery" ])) battItem = v;
    }

    CGFloat pad = 6.0;
    CGFloat gap = 3.0;

    // ---------- 1. 运营商：整项隐藏 ----------
    if (cfg.hideCarrier) {
        for (UILabel *l in carrierLabels) {
            if (l == timeLabel) continue;
            // 往上找到「挂在状态栏下面的那一层项视图」，整项隐藏；找不到就只隐藏文本
            UIView *item = l;
            UIView *candidate = nil;
            for (int i = 0; i < 6; i++) {
                UIView *parent = item.superview;
                if (!parent) break;
                if (parent == bar || IOS27ClassContains(parent, @"StatusBar")) {
                    candidate = item;
                    break;
                }
                item = parent;
            }
            if (candidate && candidate != bar) {
                candidate.hidden = YES;
            } else {
                l.hidden = YES;
            }
        }
    }

    // ---------- 2. 时间：贴左 + 加粗放大 ----------
    if (timeLabel) {
        UIView *timeItem = nil;
        UIView *v = timeLabel;
        for (int i = 0; i < 5; i++) {
            UIView *p = v.superview;
            if (!p || p == bar || IOS27ClassContains(p, @"StatusBar")) break;
            v = p;
            timeItem = v;
        }
        if (!timeItem) timeItem = timeLabel;

        IOS27StyleTimeLabels(timeItem, cfg);
        IOS27MoveToX(timeItem, pad);
    }

    // ---------- 3. 右侧：电池贴右，WiFi/信号排在它左边 ----------
    CGFloat right = W - pad;
    CGFloat battX = right;
    if (battItem && battItem != bar) {
        battItem.transform = CGAffineTransformIdentity;
        CGRect bf = battItem.frame;
        if (bf.size.width > 0 && bf.size.width < W * 0.6) {
            battX = right - bf.size.width;
            IOS27MoveToX(battItem, battX);
        }
    }

    CGFloat cursor = battX - gap;
    if (wifiItem && wifiItem != bar && wifiItem != battItem) {
        wifiItem.transform = CGAffineTransformIdentity;
        CGRect f = wifiItem.frame;
        if (f.size.width > 0 && f.size.width < W * 0.6) {
            cursor -= f.size.width;
            IOS27MoveToX(wifiItem, cursor);
            cursor -= gap;
        }
    }
    if (sigItem && sigItem != bar && sigItem != battItem) {
        sigItem.transform = CGAffineTransformIdentity;
        CGRect f = sigItem.frame;
        if (f.size.width > 0 && f.size.width < W * 0.6) {
            cursor -= f.size.width;
            IOS27MoveToX(sigItem, cursor);
        }
    }
}

#pragma mark - 找状态栏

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
                IOS27Config c = cfg;
                IOS27Relayout(v, c);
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


#pragma mark - 调试诊断（1.0.9 临时版）

static BOOL IOS27Interesting(NSString *cls)
{
    static NSArray<NSString *> *tokens = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tokens = @[ @"StatusBar", @"Legibility", @"Battery", @"Signal",
                    @"Wifi", @"WiFi", @"Time", @"Operator", @"Service" ];
    });
    for (NSString *t in tokens) {
        if ([cls containsString:t]) return YES;
    }
    return NO;
}

static void IOS27ChainOf(UIView *v, UIWindow *win, NSMutableString *out)
{
    // 打印某个视图的祖先链（含自己），只看类名和 frame
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    UIView *cur = v;
    for (int i = 0; i < 7 && cur; i++) {
        if (cur == win) { [parts addObject:@"WIN"]; break; }
        NSString *cls = NSStringFromClass(cur.class);
        if (cls.length > 28) cls = [cls substringToIndex:28];
        CGRect f = [cur convertRect:cur.bounds toView:win];
        [parts addObject:[NSString stringWithFormat:@"%@(%.0f,%.0f %.0fx%.0f)",
                          cls, f.origin.x, f.origin.y, f.size.width, f.size.height]];
        cur = cur.superview;
    }
    [out appendFormat:@"  chain: %@\n", [parts componentsJoinedByString:@" < "]];
}

static void IOS27Scan(UIView *v, UIWindow *win, NSMutableString *out,
                      NSUInteger depth, NSUInteger *lines, BOOL *foundBar)
{
    if (!v || depth > 12 || *lines > 34) return;

    NSString *cls = NSStringFromClass(v.class);
    if (!cls) cls = @"?";

    if (IOS27Interesting(cls)) {
        *foundBar = YES;
        *lines += 1;
        NSString *short_ = cls.length > 30 ? [cls substringToIndex:30] : cls;
        CGRect f = [v convertRect:v.bounds toView:win];
        [out appendFormat:@"%@%@ %.0f,%.0f %.0fx%.0f%@\n",
            (*lines % 2) ? @"  " : @" ", short_,
            f.origin.x, f.origin.y, f.size.width, f.size.height,
            v.hidden ? @" [H]" : @""];

        if ([v isKindOfClass:[UILabel class]]) {
            NSString *t = IOS27TextOfLabel((UILabel *)v);
            if (t.length) {
                if (t.length > 10) t = [t substringToIndex:10];
                [out appendFormat:@"    text=%@\n", t];
            }
            if (IOS27IsTimeText(IOS27TextOfLabel((UILabel *)v))) {
                [out appendString:@"    ^^ 这是时钟\n"];
                IOS27ChainOf(v, win, out);
            }
        }
    }

    for (UIView *sub in v.subviews) {
        IOS27Scan(sub, win, out, depth + 1, lines, foundBar);
        if (*lines > 34) return;
    }
}

static void IOS27DebugDump(void)
{
    NSMutableString *out = [NSMutableString string];
    UIApplication *app = [UIApplication sharedApplication];
    if (!app) return;

    NSMutableArray<UIWindow *> *wins = [NSMutableArray array];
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

    [out appendFormat:@"IOS27 2.2.0  windows=%lu\n", (unsigned long)wins.count];

    NSUInteger lines = 0;
    BOOL found = NO;
    for (UIWindow *win in wins) {
        if (lines > 34) break;
        [out appendFormat:@"[w] %@ L=%.0f sub=%lu\n", NSStringFromClass(win.class),
            win.windowLevel, (unsigned long)win.subviews.count];
        lines += 1;
        for (UIView *sub in win.subviews) {
            IOS27Scan(sub, win, out, 1, &lines, &found);
            if (lines > 34) break;
        }
    }

    if (!found) [out appendString:@"没有任何 StatusBar 相关视图\n"];

    [out writeToFile:@"/var/mobile/Library/Preferences/ios27statusbar.log"
          atomically:YES encoding:NSUTF8StringEncoding error:nil];

    UIWindow *host = wins.firstObject;
    for (UIWindow *w in wins) {
        if (w.isKeyWindow) { host = w; break; }
    }
    if (!host) return;

    UITextView *tv = [[UITextView alloc] initWithFrame:CGRectMake(4, 30, host.bounds.size.width - 8,
                                                                 host.bounds.size.height - 140)];
    tv.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.9];
    tv.textColor = [UIColor colorWithRed:0.45 green:1.0 blue:0.45 alpha:1.0];
    tv.font = [UIFont monospacedSystemFontOfSize:8 weight:UIFontWeightRegular];
    tv.editable = NO;
    tv.selectable = NO;
    tv.text = out;
    tv.tag = 0x2728;
    [[host viewWithTag:0x2728] removeFromSuperview];
    [host addSubview:tv];
}

#pragma mark - Hook

%hook UIStatusBar_Modern
- (void)layoutSubviews { %orig; IOS27Apply(self); }
- (void)didMoveToWindow { %orig; IOS27Apply(self); }
%end

%group IOS27LegacyHooks
%hook UIStatusBarForegroundView
- (void)layoutSubviews { %orig; IOS27Apply((UIView *)self.superview ?: (UIView *)self); }
%end
%hook UIStatusBar
- (void)layoutSubviews { %orig; IOS27Apply(self); }
%end
%end

#pragma mark - 初始化

%ctor
{
    @autoreleasepool {
        IOS27Config cfg = IOS27ReadConfig();
        NSLog(@"[IOS27StatusBar] v2.2.0 loaded enabled=%d hideCarrier=%d scale=%.2f",
              cfg.enabled, cfg.hideCarrier, cfg.timeScale);

        // Logos 要求先初始化未分组 hook 组，再初始化自定义组
        %init;

        // 旧式状态栏存在才 hook，避免 hook 到不存在的类
        if (objc_getClass("UIStatusBarForegroundView") || objc_getClass("UIStatusBar")) {
            %init(IOS27LegacyHooks);
        }

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (![UIApplication sharedApplication]) return;
            NSTimer *timer = [NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
                IOS27ApplyToStatusBars();
            }];
            [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
        });

        // 4 秒后打印一次诊断浮层（调试用）
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            IOS27DebugDump();
        });
    }
}
