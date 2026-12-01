// Glacier Client overlay. Build with the iOS 26 SDK (UIGlassEffect); older OS versions fall back to blur.
// Layout: one glass card per category, no backing panel, soft colored glows behind the cards.
#import <UIKit/UIKit.h>

#include <algorithm>
#include <cmath>
#include <string>

#include "BuildConfig.h"

static NSString* const kFabX   = @"gc.fab.x";
static NSString* const kFabY   = @"gc.fab.y";
static NSString* const kAccent = @"gc.accent";

static NSArray<UIColor*>* ThemeColors(void) {
    // Index 0 is the default accent: blue.
    return @[[UIColor colorWithRed:0.25 green:0.58 blue:1.00 alpha:1],
             [UIColor colorWithRed:0.35 green:0.85 blue:1.00 alpha:1],
             [UIColor colorWithRed:0.50 green:0.45 blue:1.00 alpha:1],
             [UIColor colorWithRed:0.30 green:0.85 blue:0.65 alpha:1],
             [UIColor colorWithRed:1.00 green:0.50 blue:0.72 alpha:1]];
}
static NSInteger gAccentIndex = 0;
static UIColor* Accent(void) { return ThemeColors()[(NSUInteger)gAccentIndex % ThemeColors().count]; }
static NSMutableSet<NSString*>* gExpanded;  // module names whose settings are open

static UIVisualEffectView* MakeGlass(CGFloat radius) {
    UIVisualEffect* fx = nil;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) {
        UIGlassEffect* g = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
        g.interactive = NO;
        fx = g;
    }
#endif
    if (!fx) fx = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
    UIVisualEffectView* v = [[UIVisualEffectView alloc] initWithEffect:fx];
    v.layer.cornerRadius = radius;
    v.layer.cornerCurve = kCACornerCurveContinuous;
    v.clipsToBounds = YES;
    v.layer.borderWidth = 1;
    v.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.20].CGColor;
    return v;
}

// ------------------------------------------------------------------ config files
static NSString* ConfigDir(void) {
    NSString* docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString* dir = [docs stringByAppendingPathComponent:@"GlacierClient/configs"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}
static NSString* SafeName(NSString* s) {
    NSString* t = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (t.length == 0 || t.length > 32) return nil;
    NSCharacterSet* ok = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 -_"];
    return [t rangeOfCharacterFromSet:ok.invertedSet].location == NSNotFound ? t : nil;
}
static NSString* SettingKey(Module* m, Setting* s) { return [NSString stringWithFormat:@"%s.%s", m->name, s->name]; }

static NSArray<NSString*>* ListConfigs(void) {
    NSMutableArray* out = [NSMutableArray array];
    for (NSString* f in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:ConfigDir() error:nil] ?: @[])
        if ([f.pathExtension isEqualToString:@"json"]) [out addObject:f.stringByDeletingPathExtension];
    return [out sortedArrayUsingSelector:@selector(compare:)];
}
static BOOL SaveConfig(NSString* rawName) {
    NSString* name = SafeName(rawName);
    if (!name) return NO;
    NSMutableDictionary *mods = [NSMutableDictionary dictionary], *sets = [NSMutableDictionary dictionary];
    for (Module* m : Modules()) {
        mods[@(m->name)] = @(m->enabled.load());
        for (Setting* s : m->settings)
            sets[SettingKey(m, s)] = s->kind == Setting::Kind::Slider ? @(s->value.load()) : @(s->index.load());
    }
    NSData* data = [NSJSONSerialization dataWithJSONObject:@{@"modules": mods, @"settings": sets}
                                                   options:NSJSONWritingPrettyPrinted error:nil];
    return data && [data writeToFile:[ConfigDir() stringByAppendingPathComponent:[name stringByAppendingString:@".json"]]
                          atomically:YES];
}
static BOOL LoadConfig(NSString* name) {
    NSData* data = [NSData dataWithContentsOfFile:
        [ConfigDir() stringByAppendingPathComponent:[name stringByAppendingString:@".json"]]];
    NSDictionary* d = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![d isKindOfClass:NSDictionary.class]) return NO;
    NSDictionary *mods = d[@"modules"], *sets = d[@"settings"];
    if (![mods isKindOfClass:NSDictionary.class] || ![sets isKindOfClass:NSDictionary.class]) return NO;
    for (Module* m : Modules()) {
        NSNumber* n = mods[@(m->name)];
        // A locked module can never be switched on from a file.
        m->enabled = ([n isKindOfClass:NSNumber.class] && n.boolValue && cfg::MissingNeeds(m->needs).empty());
        for (Setting* s : m->settings) {
            NSNumber* v = sets[SettingKey(m, s)];
            if (![v isKindOfClass:NSNumber.class] || !std::isfinite(v.doubleValue)) continue;
            if (s->kind == Setting::Kind::Slider) s->value = std::min(std::max(v.floatValue, s->min), s->max);
            else s->index = std::min(std::max(v.intValue, 0), (int)s->options.size() - 1);
        }
    }
    return YES;
}

// ------------------------------------------------------------------ setting widgets
static void StyleChip(UIButton* b, BOOL on) {
    b.backgroundColor = on ? Accent() : [UIColor colorWithWhite:1 alpha:0.10];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
}

static UIView* MakeSliderSetting(Setting* s, CGFloat w) {
    UIView* v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 52)];
    UILabel* n = [[UILabel alloc] initWithFrame:CGRectMake(16, 4, w - 90, 20)];
    n.text = @(s->name);
    n.font = [UIFont systemFontOfSize:13];
    n.textColor = [UIColor colorWithWhite:1 alpha:0.85];
    UILabel* val = [[UILabel alloc] initWithFrame:CGRectMake(w - 76, 4, 60, 20)];
    val.textAlignment = NSTextAlignmentRight;
    val.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightRegular];
    val.textColor = [UIColor colorWithWhite:1 alpha:0.85];
    val.text = [NSString stringWithFormat:@"%.1f", s->value.load()];
    UISlider* sl = [[UISlider alloc] initWithFrame:CGRectMake(14, 26, w - 28, 22)];
    sl.minimumValue = s->min;
    sl.maximumValue = s->max;
    sl.value = s->value.load();
    sl.minimumTrackTintColor = Accent();
    sl.maximumTrackTintColor = [UIColor colorWithWhite:1 alpha:0.2];
    sl.thumbTintColor = UIColor.whiteColor;
    [sl addAction:[UIAction actionWithHandler:^(UIAction* a) {
        float x = ((UISlider*)a.sender).value;
        s->value = x;
        val.text = [NSString stringWithFormat:@"%.1f", x];
    }] forControlEvents:UIControlEventValueChanged];
    [v addSubview:n]; [v addSubview:val]; [v addSubview:sl];
    return v;
}

static UIView* MakeModeSetting(Setting* s, CGFloat w) {
    UIView* v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 42)];
    CGFloat x = 16;
    for (size_t i = 0; i < s->options.size(); ++i) {
        UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
        [b setTitle:@(s->options[i]) forState:UIControlStateNormal];
        [b sizeToFit];
        b.frame = CGRectMake(x, 5, b.bounds.size.width + 20, 28);
        b.layer.cornerRadius = 9;
        b.tag = (NSInteger)i;
        StyleChip(b, (int)i == s->index.load());
        [b addAction:[UIAction actionWithHandler:^(UIAction* a) {
            UIButton* me = (UIButton*)a.sender;
            s->index = (int)me.tag;
            for (UIView* sv in me.superview.subviews)
                if ([sv isKindOfClass:UIButton.class]) StyleChip((UIButton*)sv, sv.tag == me.tag);
        }] forControlEvents:UIControlEventTouchUpInside];
        [v addSubview:b];
        x += b.bounds.size.width + 6;
    }
    return v;
}

static UIView* MakeModuleRow(Module* m, CGFloat w, void (^status)(NSString*), void (^reload)(void)) {
    UIView* row = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 38)];
    NSString* key = @(m->name);
    BOOL open = [gExpanded containsObject:key];
    std::string missing = cfg::MissingNeeds(m->needs);
    BOOL gated = !missing.empty();

    if (open) {
        UIView* bg = [[UIView alloc] initWithFrame:CGRectMake(6, 1, w - 12, 36)];
        bg.backgroundColor = [UIColor colorWithWhite:1 alpha:0.09];
        bg.layer.cornerRadius = 12;
        bg.layer.cornerCurve = kCACornerCurveContinuous;
        [row addSubview:bg];
    }
    UILabel* l = [UILabel new];
    l.text = key;
    l.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    l.textColor = [UIColor colorWithWhite:1 alpha:gated ? 0.38 : 0.95];
    [l sizeToFit];
    l.frame = CGRectMake(16, 0, MIN(l.bounds.size.width, w - 110), 38);
    [row addSubview:l];

    if (gated) {
        NSString* msg = [NSString stringWithFormat:@"%@ locked, unset: %s", key, missing.c_str()];
        UIButton* hit = [UIButton buttonWithType:UIButtonTypeCustom];
        hit.frame = CGRectMake(0, 0, w - 70, 38);
        [hit addAction:[UIAction actionWithHandler:^(UIAction*) { status(msg); }]
            forControlEvents:UIControlEventTouchUpInside];
        [row addSubview:hit];
    }
    if (!m->settings.empty()) {
        UIButton* gear = [UIButton buttonWithType:UIButtonTypeCustom];
        gear.frame = CGRectMake(CGRectGetMaxX(l.frame) + 2, 5, 28, 28);
        UIImage* img = [UIImage systemImageNamed:@"gearshape"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightRegular]];
        [gear setImage:img forState:UIControlStateNormal];
        gear.tintColor = [UIColor colorWithWhite:1 alpha:open ? 0.95 : 0.6];
        [gear addAction:[UIAction actionWithHandler:^(UIAction*) {
            if ([gExpanded containsObject:key]) [gExpanded removeObject:key]; else [gExpanded addObject:key];
            reload();
        }] forControlEvents:UIControlEventTouchUpInside];
        [row addSubview:gear];
    }
    UISwitch* sw = [UISwitch new];
    sw.transform = CGAffineTransformMakeScale(0.78, 0.78);
    sw.center = CGPointMake(w - 38, 19);
    sw.onTintColor = Accent();
    sw.on = m->enabled.load() && !gated;
    sw.enabled = !gated;
    [sw addAction:[UIAction actionWithHandler:^(UIAction* a) { m->enabled = ((UISwitch*)a.sender).isOn; }]
        forControlEvents:UIControlEventValueChanged];
    [row addSubview:sw];
    return row;
}

static CGFloat BuildModuleRows(UIView* host, CGFloat w, NSInteger cat,
                               void (^status)(NSString*), void (^reload)(void)) {
    CGFloat y = 6;
    for (Module* m : Modules()) {
        if ((NSInteger)m->category != cat) continue;
        UIView* r = MakeModuleRow(m, w, status, reload);
        r.frame = CGRectMake(0, y, w, 38);
        [host addSubview:r];
        y += 38;
        if ([gExpanded containsObject:@(m->name)]) {
            for (Setting* s : m->settings) {
                UIView* sv = s->kind == Setting::Kind::Slider ? MakeSliderSetting(s, w) : MakeModeSetting(s, w);
                sv.frame = CGRectMake(0, y, w, sv.bounds.size.height);
                [host addSubview:sv];
                y += sv.bounds.size.height;
            }
        }
    }
    return y + 8;
}

// ------------------------------------------------------------------ card
@interface CardView : UIView
- (instancetype)initWithTitle:(NSString*)t symbol:(NSString*)sym width:(CGFloat)w maxHeight:(CGFloat)mh
                      builder:(CGFloat (^)(UIView* host, CGFloat width))b;
- (void)reload;
@end

@implementation CardView {
    UIVisualEffectView* _glass;
    UIScrollView* _scroll;
    UIView* _host;
    CGFloat (^_builder)(UIView*, CGFloat);
    CGFloat _w, _maxH;
}
static const CGFloat kHeaderH = 46;

- (instancetype)initWithTitle:(NSString*)t symbol:(NSString*)sym width:(CGFloat)w maxHeight:(CGFloat)mh
                      builder:(CGFloat (^)(UIView*, CGFloat))b {
    if ((self = [super initWithFrame:CGRectMake(0, 0, w, 120)])) {
        _w = w; _maxH = mh; _builder = [b copy];
        self.layer.shadowColor = Accent().CGColor;  // the glow around the card
        self.layer.shadowOpacity = 0.38;
        self.layer.shadowRadius = 22;
        self.layer.shadowOffset = CGSizeZero;

        _glass = MakeGlass(22);
        [self addSubview:_glass];
        UIView* head = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, kHeaderH)];
        head.backgroundColor = [UIColor colorWithWhite:1 alpha:0.06];
        UILabel* h = [[UILabel alloc] initWithFrame:head.bounds];
        h.textAlignment = NSTextAlignmentCenter;
        NSTextAttachment* at = [NSTextAttachment new];
        at.image = [[UIImage systemImageNamed:sym] imageWithTintColor:Accent() renderingMode:UIImageRenderingModeAlwaysOriginal];
        NSMutableAttributedString* as = [[NSMutableAttributedString alloc] initWithAttributedString:
                                         [NSAttributedString attributedStringWithAttachment:at]];
        [as appendAttributedString:[[NSAttributedString alloc] initWithString:[@"  " stringByAppendingString:t]
            attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:16 weight:UIFontWeightMedium],
                         NSForegroundColorAttributeName: UIColor.whiteColor}]];
        h.attributedText = as;
        [head addSubview:h];
        UIView* sep = [[UIView alloc] initWithFrame:CGRectMake(0, kHeaderH - 0.5, w, 0.5)];
        sep.backgroundColor = [UIColor colorWithWhite:1 alpha:0.18];
        [head addSubview:sep];
        [_glass.contentView addSubview:head];

        _scroll = [UIScrollView new];
        _scroll.showsVerticalScrollIndicator = NO;
        [_glass.contentView addSubview:_scroll];
        _host = [UIView new];
        [_scroll addSubview:_host];
        [self applyHeight:[self rebuild] animated:NO];
    }
    return self;
}
- (CGFloat)rebuild {
    for (UIView* v in [_host.subviews copy]) [v removeFromSuperview];
    CGFloat h = _builder(_host, _w);
    _host.frame = CGRectMake(0, 0, _w, h);
    _scroll.contentSize = CGSizeMake(_w, h);
    return h;
}
- (void)applyHeight:(CGFloat)contentH animated:(BOOL)animated {
    CGFloat body = MIN(contentH, MAX(_maxH - kHeaderH, 60));
    void (^apply)(void) = ^{
        CGRect f = self.frame;
        f.size.height = kHeaderH + body;
        self.frame = f;
        self->_glass.frame = self.bounds;
        self->_scroll.frame = CGRectMake(0, kHeaderH, self->_w, body);
    };
    if (animated) [UIView animateWithDuration:0.22 animations:apply]; else apply();
}
- (void)reload { [self applyHeight:[self rebuild] animated:YES]; }
- (void)layoutSubviews {
    [super layoutSubviews];
    self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.bounds cornerRadius:22].CGPath;
}
@end

// ------------------------------------------------------------------ overlay
@interface PassWindow : UIWindow
@end
@implementation PassWindow
- (UIView*)hitTest:(CGPoint)p withEvent:(UIEvent*)e {
    UIView* v = [super hitTest:p withEvent:e];
    return (v == self || v == self.rootViewController.view) ? nil : v;
}
@end

@interface PassScroll : UIScrollView
@end
@implementation PassScroll
- (UIView*)hitTest:(CGPoint)p withEvent:(UIEvent*)e {
    UIView* v = [super hitTest:p withEvent:e];
    return v == self ? nil : v;  // empty space between cards falls through to the game
}
@end

@interface OverlayVC : UIViewController <UITextFieldDelegate>
@end
@implementation OverlayVC {
    UIView* _stage;
    PassScroll* _scroll;
    NSArray<CAGradientLayer*>* _glows;
    UIVisualEffectView* _pill;
    UILabel* _status;
    UIButton* _fab;
    UIImageView* _fabIcon;
    NSMutableArray<CardView*>* _cards;
    NSString* _cfgName;
    CGFloat _colW, _maxH;
    BOOL _open, _fabPlaced;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    gExpanded = [NSMutableSet set];
    gAccentIndex = [NSUserDefaults.standardUserDefaults integerForKey:kAccent];
    _cfgName = @"";
    _cards = [NSMutableArray array];

    _stage = [UIView new];
    _stage.hidden = YES;
    _stage.alpha = 0;
    [self.view addSubview:_stage];

    NSMutableArray* gl = [NSMutableArray array];
    for (int i = 0; i < 3; ++i) {
        CAGradientLayer* g = [CAGradientLayer layer];
        g.type = kCAGradientLayerRadial;
        g.startPoint = CGPointMake(0.5, 0.5);
        g.endPoint = CGPointMake(1, 1);
        g.locations = @[@0, @1];
        [_stage.layer addSublayer:g];
        [gl addObject:g];
    }
    _glows = gl;
    [self applyGlowColors];

    _scroll = [PassScroll new];
    _scroll.showsHorizontalScrollIndicator = NO;
    _scroll.clipsToBounds = NO;
    [_stage addSubview:_scroll];

    _pill = MakeGlass(18);
    _status = [UILabel new];
    _status.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    _status.textColor = [UIColor colorWithWhite:1 alpha:0.75];
    _status.numberOfLines = 2;
    _status.textAlignment = NSTextAlignmentCenter;
    [_pill.contentView addSubview:_status];
    [_stage addSubview:_pill];
    [self refreshStatus];

    _fab = [UIButton buttonWithType:UIButtonTypeCustom];
    _fab.frame = CGRectMake(0, 0, 56, 56);
    UIVisualEffectView* g = MakeGlass(28);
    g.frame = _fab.bounds;
    g.userInteractionEnabled = NO;
    [_fab addSubview:g];
    _fabIcon = [[UIImageView alloc] initWithFrame:_fab.bounds];
    _fabIcon.contentMode = UIViewContentModeCenter;
    _fabIcon.userInteractionEnabled = NO;
    [_fab addSubview:_fabIcon];
    [self updateFabIcon];
    [_fab addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [_fab addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragFab:)]];
    [self.view addSubview:_fab];
}

- (void)applyGlowColors {
    NSArray<UIColor*>* c = @[[Accent() colorWithAlphaComponent:0.55],
                             [UIColor colorWithRed:0.10 green:0.65 blue:0.75 alpha:0.45],
                             [UIColor colorWithRed:0.85 green:0.30 blue:0.50 alpha:0.42]];
    for (int i = 0; i < 3; ++i)
        _glows[i].colors = @[(id)c[i].CGColor, (id)[c[i] colorWithAlphaComponent:0].CGColor];
}

- (void)updateFabIcon {
    UIImageSymbolConfiguration* cfgSym =
        [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightSemibold];
    _fabIcon.image = [UIImage systemImageNamed:_open ? @"xmark" : @"slider.horizontal.3" withConfiguration:cfgSym];
    _fabIcon.tintColor = _open ? UIColor.whiteColor : Accent();
}

- (void)setStatus:(NSString*)s { _status.text = s; }
- (void)refreshStatus {
    size_t locked = 0;
    for (Module* m : Modules()) if (!cfg::MissingNeeds(m->needs).empty()) ++locked;
    _status.text = [NSString stringWithFormat:@"%s | build %s | %zu/%zu locked, tap a locked row for details",
                    cfg::ImageStatus().c_str(), cfg::Config().gameVersion, locked, Modules().size()];
}

- (CGFloat)buildConfigs:(UIView*)host width:(CGFloat)w {
    __weak OverlayVC* ws = self;
    CGFloat y = 10;
    NSArray<NSString*>* names = ListConfigs();
    if (names.count == 0) {
        UILabel* l = [[UILabel alloc] initWithFrame:CGRectMake(16, y, w - 32, 30)];
        l.text = @"No saved configs yet";
        l.font = [UIFont systemFontOfSize:14];
        l.textColor = [UIColor colorWithWhite:1 alpha:0.55];
        [host addSubview:l];
        y += 34;
    }
    for (NSString* n in names) {
        UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(18, y, w - 28, 34);
        b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        b.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
        [b setTitle:n forState:UIControlStateNormal];
        [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        [b addAction:[UIAction actionWithHandler:^(UIAction*) {
            OverlayVC* s = ws; if (!s) return;
            BOOL ok = LoadConfig(n);
            [s reloadAll];
            [s setStatus:ok ? [NSString stringWithFormat:@"loaded %@", n] : @"load failed, file invalid"];
        }] forControlEvents:UIControlEventTouchUpInside];
        [host addSubview:b];
        y += 36;
    }
    UITextField* f = [[UITextField alloc] initWithFrame:CGRectMake(12, y + 4, w - 24, 42)];
    f.backgroundColor = [UIColor colorWithWhite:0 alpha:0.28];
    f.layer.cornerRadius = 12;
    f.layer.borderWidth = 0.5;
    f.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.18].CGColor;
    f.textColor = UIColor.whiteColor;
    f.font = [UIFont systemFontOfSize:14];
    f.attributedPlaceholder = [[NSAttributedString alloc] initWithString:@"Config name"
        attributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:1 alpha:0.45]}];
    f.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 12, 1)];
    f.leftViewMode = UITextFieldViewModeAlways;
    f.autocorrectionType = UITextAutocorrectionTypeNo;
    f.autocapitalizationType = UITextAutocapitalizationTypeNone;
    f.returnKeyType = UIReturnKeyDone;
    f.text = _cfgName;
    f.delegate = self;
    [f addAction:[UIAction actionWithHandler:^(UIAction* a) { OverlayVC* s = ws; if (s) s->_cfgName = ((UITextField*)a.sender).text ?: @""; }]
        forControlEvents:UIControlEventEditingChanged];
    [host addSubview:f];
    y += 52;

    UIButton* save = [UIButton buttonWithType:UIButtonTypeCustom];
    save.frame = CGRectMake(12, y, w - 24, 42);
    save.backgroundColor = Accent();
    save.layer.cornerRadius = 12;
    save.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    [save setTitle:@"Save current" forState:UIControlStateNormal];
    [save addAction:[UIAction actionWithHandler:^(UIAction*) {
        OverlayVC* s = ws; if (!s) return;
        BOOL ok = SaveConfig(s->_cfgName);
        [s setStatus:ok ? [NSString stringWithFormat:@"saved %@", SafeName(s->_cfgName)]
                        : @"name must be 1-32 letters, digits, space, - or _"];
        if (ok) { s->_cfgName = @""; [s reloadAll]; }
    }] forControlEvents:UIControlEventTouchUpInside];
    [host addSubview:save];
    y += 50;

    UIButton* prim = [UIButton buttonWithType:UIButtonTypeCustom];
    prim.frame = CGRectMake(0, y, w, 40);
    UILabel* pl = [[UILabel alloc] initWithFrame:CGRectMake(16, 0, 120, 40)];
    pl.text = @"Primary";
    pl.font = [UIFont systemFontOfSize:15];
    pl.textColor = UIColor.whiteColor;
    pl.userInteractionEnabled = NO;
    [prim addSubview:pl];
    UIView* sw = [[UIView alloc] initWithFrame:CGRectMake(w - 62, 9, 46, 22)];
    sw.backgroundColor = Accent();
    sw.layer.cornerRadius = 8;
    sw.userInteractionEnabled = NO;
    [prim addSubview:sw];
    [prim addAction:[UIAction actionWithHandler:^(UIAction*) {
        OverlayVC* s = ws; if (!s) return;
        gAccentIndex = (gAccentIndex + 1) % (NSInteger)ThemeColors().count;
        [NSUserDefaults.standardUserDefaults setInteger:gAccentIndex forKey:kAccent];
        [s restyle];
    }] forControlEvents:UIControlEventTouchUpInside];
    [host addSubview:prim];
    y += 44;
    return y + 6;
}

- (BOOL)textFieldShouldReturn:(UITextField*)f { [f resignFirstResponder]; return YES; }

- (void)buildCards {
    for (CardView* c in _cards) [c removeFromSuperview];
    [_cards removeAllObjects];
    NSArray* titles = @[@"Combat", @"Movement", @"Player", @"Render", @"Misc", @"Configs"];
    NSArray* symbols = @[@"flame", @"figure.walk", @"person", @"eye", @"sparkles", @"folder"];
    __weak OverlayVC* ws = self;
    const CGFloat pad = 16, gap = 12;
    for (NSUInteger i = 0; i < titles.count; ++i) {
        __block __weak CardView* weakCard = nil;
        CGFloat (^builder)(UIView*, CGFloat);
        if (i < 5) {
            builder = ^CGFloat(UIView* host, CGFloat w) {
                return BuildModuleRows(host, w, (NSInteger)i,
                    ^(NSString* s) { [ws setStatus:s]; },
                    ^{ [weakCard reload]; });
            };
        } else {
            builder = ^CGFloat(UIView* host, CGFloat w) { return [ws buildConfigs:host width:w]; };
        }
        CardView* c = [[CardView alloc] initWithTitle:titles[i] symbol:symbols[i] width:_colW maxHeight:_maxH builder:builder];
        weakCard = c;
        CGRect f = c.frame;
        f.origin = CGPointMake(pad + i * (_colW + gap), 0);
        c.frame = f;
        [_scroll addSubview:c];
        [_cards addObject:c];
    }
    _scroll.contentSize = CGSizeMake(pad * 2 + titles.count * _colW + (titles.count - 1) * gap, 1);
}

- (void)reloadAll { for (CardView* c in _cards) [c reload]; }
- (void)restyle {
    [self applyGlowColors];
    [self updateFabIcon];
    _colW = 0;  // force a rebuild so card glows, headers and switches pick up the new accent
    [self.view setNeedsLayout];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    UIEdgeInsets s = self.view.safeAreaInsets;
    _stage.frame = b;
    _scroll.frame = CGRectMake(0, s.top + 24, b.size.width, MAX(b.size.height - s.top - 24 - 100, 100));

    CGFloat colW = MAX(190, MIN(270, (b.size.width - 32 - 36) / 4));
    CGFloat maxH = MAX(200, _scroll.bounds.size.height);
    if (fabs(colW - _colW) > 0.5 || fabs(maxH - _maxH) > 0.5) {
        _colW = colW; _maxH = maxH;
        [self buildCards];
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    struct { CGFloat x, y, d; } gp[3] = {{0.10, 0.12, 640}, {0.32, 0.92, 560}, {0.82, 0.62, 620}};
    for (int i = 0; i < 3; ++i)
        _glows[i].frame = CGRectMake(b.size.width * gp[i].x - gp[i].d / 2, b.size.height * gp[i].y - gp[i].d / 2, gp[i].d, gp[i].d);
    [CATransaction commit];

    CGFloat pw = MIN(b.size.width - 160, 760);
    _pill.frame = CGRectMake((b.size.width - pw) / 2, b.size.height - s.bottom - 60, pw, 40);
    _status.frame = CGRectInset(_pill.bounds, 14, 2);

    if (!_fabPlaced) {
        NSUserDefaults* d = NSUserDefaults.standardUserDefaults;
        CGPoint c = CGPointMake(b.size.width - 46, b.size.height - 60);
        if ([d objectForKey:kFabX]) c = CGPointMake([d doubleForKey:kFabX], [d doubleForKey:kFabY]);
        _fab.center = [self clamp:c];
        _fabPlaced = YES;
    } else {
        _fab.center = [self clamp:_fab.center];
    }
}

- (CGPoint)clamp:(CGPoint)p {
    UIEdgeInsets s = self.view.safeAreaInsets;
    CGRect b = self.view.bounds;
    p.x = MIN(MAX(p.x, 28 + s.left), b.size.width - 28 - s.right);
    p.y = MIN(MAX(p.y, 28 + s.top), b.size.height - 28 - s.bottom);
    return p;
}

- (void)dragFab:(UIPanGestureRecognizer*)g {
    CGPoint t = [g translationInView:self.view];
    if (g.state == UIGestureRecognizerStateChanged) {
        _fab.center = [self clamp:CGPointMake(_fab.center.x + t.x, _fab.center.y + t.y)];
        [g setTranslation:CGPointZero inView:self.view];
    } else if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled) {
        CGRect b = self.view.bounds;
        UIEdgeInsets s = self.view.safeAreaInsets;
        CGPoint c = _fab.center;
        c.x = c.x < b.size.width / 2 ? 34 + s.left : b.size.width - 34 - s.right;
        [UIView animateWithDuration:0.25 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0 options:0
                         animations:^{ self->_fab.center = c; } completion:nil];
        NSUserDefaults* d = NSUserDefaults.standardUserDefaults;
        [d setDouble:c.x forKey:kFabX];
        [d setDouble:c.y forKey:kFabY];
    }
}

- (void)togglePanel {
    _open = !_open;
    [self.view endEditing:YES];
    if (_open) { [self refreshStatus]; [self reloadAll]; _stage.hidden = NO; }
    [UIView transitionWithView:_fabIcon duration:0.15 options:UIViewAnimationOptionTransitionCrossDissolve
                    animations:^{ [self updateFabIcon]; } completion:nil];
    [UIView animateWithDuration:0.25 animations:^{ self->_stage.alpha = self->_open ? 1 : 0; }
                     completion:^(BOOL) { if (!self->_open) self->_stage.hidden = YES; }];
}
@end

// ------------------------------------------------------------------ entry
static PassWindow* gWindow;

static void Install(void) {
    if (gWindow) return;
    UIWindowScene* scene = nil;
    for (UIScene* s in UIApplication.sharedApplication.connectedScenes) {
        if ([s isKindOfClass:UIWindowScene.class] && s.activationState == UISceneActivationStateForegroundActive) {
            scene = (UIWindowScene*)s;
            break;
        }
    }
    if (!scene) return;  // retried on the next didBecomeActive
    gWindow = [[PassWindow alloc] initWithWindowScene:scene];
    gWindow.windowLevel = UIWindowLevelAlert + 1;
    gWindow.backgroundColor = UIColor.clearColor;
    gWindow.rootViewController = [OverlayVC new];
    gWindow.hidden = NO;
}

__attribute__((constructor)) static void GlacierClientInit(void) {
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                    object:nil queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification*) { Install(); }];
}
