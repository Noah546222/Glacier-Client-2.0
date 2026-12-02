// Glacier Client 2.0 overlay. In-process this time: no relay, no HTTP. Every toggle and slider
// writes straight into a core::Module living in core::ModuleRegistry, in the same process as the
// game. Build with the iOS 26 SDK (UIGlassEffect); older OS versions fall back to blur.
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

#include "Engine/GameCore.h"
#include "Engine/ModuleBase.h"
#include "Engine/RegisterAllModules.h"
#include "Engine/RenderData.h"

using core::Category;
using core::Module;
using core::ModuleRegistry;
using core::Resolver;
using core::Setting;

static NSString* const kFabX = @"gc2.fab.x";
static NSString* const kFabY = @"gc2.fab.y";
static NSMutableSet<NSString*>* gExpanded;

// ------------------------------------------------------------------ GUI Color / Adjustments bridge
static UIColor* Accent(void) {
    Module* c = ModuleRegistry::instance().find("GuiColor");
    float r = c ? c->setting("Red")->floatValue.load() / 255.f : 0.27f;
    float g = c ? c->setting("Green")->floatValue.load() / 255.f : 0.59f;
    float b = c ? c->setting("Blue")->floatValue.load() / 255.f : 1.0f;
    return [UIColor colorWithRed:r green:g blue:b alpha:1];
}
static BOOL AdjustmentOn(const char* name) {
    Module* a = ModuleRegistry::instance().find("GuiAdjustments");
    return a ? a->setting(name)->asBool() : YES;
}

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

static const char* CategoryTitle(Category c) {
    switch (c) {
        case Category::Combat: return "Combat";
        case Category::Render: return "Render";
        case Category::Movement: return "Movement";
        case Category::Player: return "Player";
        case Category::Other: return "Other";
    }
    return "?";
}
static const char* CategorySymbol(Category c) {
    switch (c) {
        case Category::Combat: return "flame";
        case Category::Render: return "eye";
        case Category::Movement: return "figure.walk";
        case Category::Player: return "person";
        case Category::Other: return "sparkles";
    }
    return "questionmark";
}

// ------------------------------------------------------------------ setting widgets
static void StyleChip(UIButton* b, BOOL on) {
    b.backgroundColor = on ? Accent() : [UIColor colorWithWhite:1 alpha:0.10];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
}

static UIView* MakeSliderSetting(Setting* s, CGFloat w) {
    UIView* v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 52)];
    UILabel* n = [[UILabel alloc] initWithFrame:CGRectMake(16, 4, w - 90, 20)];
    n.text = @(s->name.c_str());
    n.font = [UIFont systemFontOfSize:13];
    n.textColor = [UIColor colorWithWhite:1 alpha:0.85];
    UILabel* val = [[UILabel alloc] initWithFrame:CGRectMake(w - 76, 4, 60, 20)];
    val.textAlignment = NSTextAlignmentRight;
    val.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightRegular];
    val.textColor = [UIColor colorWithWhite:1 alpha:0.85];
    val.text = [NSString stringWithFormat:@"%.2f", s->floatValue.load()];
    UISlider* sl = [[UISlider alloc] initWithFrame:CGRectMake(14, 26, w - 28, 22)];
    sl.minimumValue = s->min; sl.maximumValue = s->max; sl.value = s->floatValue.load();
    sl.minimumTrackTintColor = Accent();
    sl.maximumTrackTintColor = [UIColor colorWithWhite:1 alpha:0.2];
    sl.thumbTintColor = UIColor.whiteColor;
    [sl addAction:[UIAction actionWithHandler:^(UIAction* a) {
        float x = ((UISlider*)a.sender).value;
        s->floatValue = x;
        val.text = [NSString stringWithFormat:@"%.2f", x];
    }] forControlEvents:UIControlEventValueChanged];
    [v addSubview:n]; [v addSubview:val]; [v addSubview:sl];
    return v;
}

static UIView* MakeToggleSetting(Setting* s, CGFloat w) {
    UIView* v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 32)];
    UILabel* n = [[UILabel alloc] initWithFrame:CGRectMake(16, 0, w - 70, 32)];
    n.text = @(s->name.c_str());
    n.font = [UIFont systemFontOfSize:13];
    n.textColor = [UIColor colorWithWhite:1 alpha:0.85];
    UISwitch* sw = [UISwitch new];
    sw.transform = CGAffineTransformMakeScale(0.7, 0.7);
    sw.center = CGPointMake(w - 32, 16);
    sw.onTintColor = Accent();
    sw.on = s->asBool();
    [sw addAction:[UIAction actionWithHandler:^(UIAction* a) { s->floatValue = ((UISwitch*)a.sender).isOn ? 1.f : 0.f; }]
        forControlEvents:UIControlEventValueChanged];
    [v addSubview:n]; [v addSubview:sw];
    return v;
}

static UIView* MakeChoiceSetting(Setting* s, CGFloat w) {
    CGFloat x = 16, y = 5, lineH = 28, rowW = w - 32;
    NSMutableArray* buttons = [NSMutableArray array];
    for (size_t i = 0; i < s->choices.size(); ++i) {
        UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
        [b setTitle:@(s->choices[i].c_str()) forState:UIControlStateNormal];
        [b sizeToFit];
        CGFloat bw = b.bounds.size.width + 20;
        if (x + bw > 16 + rowW && x > 16) { x = 16; y += lineH + 4; }
        b.frame = CGRectMake(x, y, bw, 26);
        b.layer.cornerRadius = 9;
        b.tag = (NSInteger)i;
        StyleChip(b, (int)i == s->choiceIndex.load());
        [buttons addObject:b];
        x += bw + 6;
    }
    UIView* v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, y + lineH + 6)];
    for (NSUInteger i = 0; i < buttons.count; ++i) {
        UIButton* b = buttons[i];
        [b addAction:[UIAction actionWithHandler:^(UIAction* a) {
            UIButton* me = (UIButton*)a.sender;
            s->choiceIndex = (int)me.tag;
            for (UIButton* sib in buttons) StyleChip(sib, sib.tag == me.tag);
        }] forControlEvents:UIControlEventTouchUpInside];
        [v addSubview:b];
    }
    return v;
}

static UIView* MakeSettingView(Setting* s, CGFloat w) {
    switch (s->kind) {
        case Setting::Kind::Slider: return MakeSliderSetting(s, w);
        case Setting::Kind::Toggle: return MakeToggleSetting(s, w);
        case Setting::Kind::Choice: return MakeChoiceSetting(s, w);
    }
    return [[UIView alloc] initWithFrame:CGRectZero];
}

static UIView* MakeModuleRow(Module* m, CGFloat w, void (^reload)(void)) {
    UIView* row = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 38)];
    NSString* key = @(m->name().c_str());
    BOOL open = [gExpanded containsObject:key];
    BOOL ready = m->ready();
    BOOL hasSettings = !m->settings().empty();

    if (open) {
        UIView* bg = [[UIView alloc] initWithFrame:CGRectMake(6, 1, w - 12, 36)];
        bg.backgroundColor = [UIColor colorWithWhite:1 alpha:0.09];
        bg.layer.cornerRadius = 12;
        [row addSubview:bg];
    }
    UILabel* l = [UILabel new];
    l.text = key;
    l.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    l.textColor = [UIColor colorWithWhite:1 alpha:ready ? 0.95 : 0.38];
    [l sizeToFit];
    l.frame = CGRectMake(16, 0, MIN(l.bounds.size.width, w - 110), 38);
    [row addSubview:l];

    if (!ready) {
        NSString* missing = @(Resolver::instance().missing(m->needs()).c_str());
        NSString* msg = [NSString stringWithFormat:@"%@ locked, unset: %@", key, missing];
        UIButton* hit = [UIButton buttonWithType:UIButtonTypeCustom];
        hit.frame = CGRectMake(0, 0, w - 70, 38);
        [hit addAction:[UIAction actionWithHandler:^(UIAction*) {
            UIAlertController* ac = [UIAlertController alertControllerWithTitle:@"Locked"
                message:msg preferredStyle:UIAlertControllerStyleAlert];
            [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            UIWindow* kw = UIApplication.sharedApplication.connectedScenes.anyObject
                ? ((UIWindowScene*)UIApplication.sharedApplication.connectedScenes.anyObject).windows.firstObject : nil;
            [kw.rootViewController presentViewController:ac animated:YES completion:nil];
        }] forControlEvents:UIControlEventTouchUpInside];
        [row addSubview:hit];
    }
    if (hasSettings) {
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
    sw.on = m->enabled() && ready;
    sw.enabled = ready;
    [sw addAction:[UIAction actionWithHandler:^(UIAction* a) { m->setEnabled(((UISwitch*)a.sender).isOn); }]
        forControlEvents:UIControlEventValueChanged];
    [row addSubview:sw];
    return row;
}

static CGFloat BuildModuleRows(UIView* host, CGFloat w, Category category, void (^reload)(void)) {
    CGFloat y = 6;
    for (auto& m : ModuleRegistry::instance().all()) {
        if (m->category() != category) continue;
        UIView* r = MakeModuleRow(m.get(), w, reload);
        r.frame = CGRectMake(0, y, w, 38);
        [host addSubview:r];
        y += 38;
        if ([gExpanded containsObject:@(m->name().c_str())]) {
            for (auto& s : m->settings()) {
                UIView* sv = MakeSettingView(s.get(), w);
                if (sv.bounds.size.height <= 0) continue;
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
        self.layer.shadowColor = Accent().CGColor;
        self.layer.shadowOpacity = AdjustmentOn("Glow") ? 0.38 : 0.0;
        self.layer.shadowRadius = 22;
        self.layer.shadowOffset = CGSizeZero;
        _glass = MakeGlass(22);
        if (!AdjustmentOn("BlurBackground")) _glass.contentView.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.92];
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
        CGRect f = self.frame; f.size.height = kHeaderH + body; self.frame = f;
        self->_glass.frame = self.bounds;
        self->_scroll.frame = CGRectMake(0, kHeaderH, self->_w, body);
    };
    BOOL animate = animated && AdjustmentOn("OpenAnimation");
    if (animate) [UIView animateWithDuration:0.22 animations:apply]; else apply();
}
- (void)reload { [self applyHeight:[self rebuild] animated:YES]; }
- (void)layoutSubviews {
    [super layoutSubviews];
    self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.bounds cornerRadius:22].CGPath;
}
@end

// ------------------------------------------------------------------ world-space overlay canvas
// Draws ESP boxes, tracers, name tags, the ChinaHat cone, the KillAura ring, and hit effects, all
// from each module's own computed screen points (see RenderModules.mm / CombatModules.mm). While
// Need::ViewProjMatrix stays unset, every one of these getters returns nothing, so this layer is
// simply blank; it starts drawing the moment that Need is wired.
@interface WorldCanvas : UIView
@end
@implementation WorldCanvas
- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;
    CGContextSetLineWidth(ctx, 2);
    auto& data = core::RenderData::instance();

    Module* esp = ModuleRegistry::instance().find("ESP");
    if (esp && esp->enabled() && esp->ready() && data.espBoxes) {
        CGContextSetStrokeColorWithColor(ctx, Accent().CGColor);
        for (auto& b : data.espBoxes()) {
            CGContextStrokeRect(ctx, CGRectMake(b.topLeft.x, b.topLeft.y,
                                                 b.bottomRight.x - b.topLeft.x, b.bottomRight.y - b.topLeft.y));
        }
    }
    Module* tr = ModuleRegistry::instance().find("Tracers");
    if (tr && tr->enabled() && tr->ready() && data.tracerPoints) {
        CGContextSetStrokeColorWithColor(ctx, [Accent() colorWithAlphaComponent:0.7].CGColor);
        for (auto& p : data.tracerPoints()) {
            CGContextMoveToPoint(ctx, self.bounds.size.width / 2, self.bounds.size.height);
            CGContextAddLineToPoint(ctx, p.x, p.y);
            CGContextStrokePath(ctx);
        }
    }
    // ChinaHat, the KillAura ring and HitEffects are world-space points, not yet screen-projected
    // here; once Need::ViewProjMatrix is wired, project data.chinaHatHeadWorldPos() /
    // data.killAuraRingWorldPos() / data.drainHitEffects() through it the same way ESP does.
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
    return v == self ? nil : v;
}
@end

@interface OverlayVC : UIViewController
@end
@implementation OverlayVC {
    UIView* _stage;
    PassScroll* _scroll;
    WorldCanvas* _canvas;
    UIVisualEffectView* _pill;
    UILabel* _status;
    UILabel* _arrayList;
    UIButton* _fab;
    UIImageView* _fabIcon;
    NSMutableArray<CardView*>* _cards;
    CGFloat _colW, _maxH;
    BOOL _open, _fabPlaced;
    NSTimer* _refreshTimer;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    gExpanded = [NSMutableSet set];
    _cards = [NSMutableArray array];

    _canvas = [WorldCanvas new];
    _canvas.backgroundColor = UIColor.clearColor;
    _canvas.userInteractionEnabled = NO;
    [self.view addSubview:_canvas];

    _arrayList = [UILabel new];
    _arrayList.numberOfLines = 0;
    _arrayList.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    _arrayList.textColor = UIColor.whiteColor;
    _arrayList.textAlignment = NSTextAlignmentRight;
    [self.view addSubview:_arrayList];

    _stage = [UIView new];
    _stage.hidden = YES;
    _stage.alpha = 0;
    [self.view addSubview:_stage];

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

    _fab = [UIButton buttonWithType:UIButtonTypeCustom];
    _fab.frame = CGRectMake(0, 0, 56, 56);
    UIVisualEffectView* g = MakeGlass(28);
    g.frame = _fab.bounds; g.userInteractionEnabled = NO;
    [_fab addSubview:g];
    _fabIcon = [[UIImageView alloc] initWithFrame:_fab.bounds];
    _fabIcon.contentMode = UIViewContentModeCenter;
    _fabIcon.userInteractionEnabled = NO;
    [_fab addSubview:_fabIcon];
    [self updateFabIcon];
    [_fab addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [_fab addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragFab:)]];
    [self.view addSubview:_fab];

    _refreshTimer = [NSTimer scheduledTimerWithTimeInterval:1.0/30.0 repeats:YES block:^(NSTimer* t) {
        [self->_canvas setNeedsDisplay];
        [self refreshArrayList];
        if (self->_open) [self refreshStatus];
    }];
}

- (void)refreshStatus {
    auto status = core::checkMinecraftImage();
    NSString* img = !status.found ? @"game not found"
        : [NSString stringWithFormat:@"image found, size 0x%llx (expected size unset: unverified)", (unsigned long long)status.size];
    size_t locked = 0, total = 0;
    for (auto& m : ModuleRegistry::instance().all()) { total++; if (!m->ready()) locked++; }
    _status.text = [NSString stringWithFormat:@"Glacier Client 2.0 | %@ | %zu/%zu locked", img, locked, total];
}

- (void)refreshArrayList {
    Module* al = ModuleRegistry::instance().find("ArrayList");
    if (!al || !al->setting("Enabled")->asBool()) { _arrayList.text = @""; return; }
    NSMutableString* s = [NSMutableString string];
    for (auto& m : ModuleRegistry::instance().all()) {
        if (m->enabled() && m->ready()) [s appendFormat:@"%s\n", m->name().c_str()];
    }
    _arrayList.text = s;
}

- (void)buildCards {
    for (CardView* c in _cards) [c removeFromSuperview];
    [_cards removeAllObjects];
    core::Category cats[] = {core::Category::Combat, core::Category::Movement, core::Category::Player,
                              core::Category::Render, core::Category::Other};
    __weak OverlayVC* ws = self;
    const CGFloat pad = 16, gap = 12;
    for (size_t i = 0; i < 5; ++i) {
        core::Category cat = cats[i];
        __block __weak CardView* weakCard = nil;
        CGFloat (^builder)(UIView*, CGFloat) = ^CGFloat(UIView* host, CGFloat w) {
            return BuildModuleRows(host, w, cat, ^{ [weakCard reload]; });
        };
        CardView* c = [[CardView alloc] initWithTitle:@(CategoryTitle(cat)) symbol:@(CategorySymbol(cat))
                                                 width:_colW maxHeight:_maxH builder:builder];
        weakCard = c;
        CGRect f = c.frame; f.origin = CGPointMake(pad + i * (_colW + gap), 0); c.frame = f;
        [_scroll addSubview:c];
        [_cards addObject:c];
    }
    _scroll.contentSize = CGSizeMake(pad * 2 + 5 * _colW + 4 * gap, 1);
}
- (void)reloadAll { for (CardView* c in _cards) [c reload]; }

- (void)updateFabIcon {
    UIImageSymbolConfiguration* cfg = [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightSemibold];
    _fabIcon.image = [UIImage systemImageNamed:_open ? @"xmark" : @"slider.horizontal.3" withConfiguration:cfg];
    _fabIcon.tintColor = _open ? UIColor.whiteColor : Accent();
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    UIEdgeInsets s = self.view.safeAreaInsets;
    _canvas.frame = b;
    _arrayList.frame = CGRectMake(b.size.width - 220, s.top + 12, 204, 300);
    _stage.frame = b;
    _scroll.frame = CGRectMake(0, s.top + 24, b.size.width, MAX(b.size.height - s.top - 24 - 100, 100));
    CGFloat colW = MAX(190, MIN(270, (b.size.width - 32 - 36) / 4));
    CGFloat maxH = MAX(200, _scroll.bounds.size.height);
    if (fabs(colW - _colW) > 0.5 || fabs(maxH - _maxH) > 0.5) { _colW = colW; _maxH = maxH; [self buildCards]; }
    CGFloat pw = MIN(b.size.width - 160, 760);
    _pill.frame = CGRectMake((b.size.width - pw) / 2, b.size.height - s.bottom - 60, pw, 40);
    _status.frame = CGRectInset(_pill.bounds, 14, 2);
    if (!_fabPlaced) {
        NSUserDefaults* d = NSUserDefaults.standardUserDefaults;
        CGPoint c = CGPointMake(b.size.width - 46, b.size.height - 60);
        if ([d objectForKey:kFabX]) c = CGPointMake([d doubleForKey:kFabX], [d doubleForKey:kFabY]);
        _fab.center = [self clamp:c]; _fabPlaced = YES;
    } else {
        _fab.center = [self clamp:_fab.center];
    }
}
- (CGPoint)clamp:(CGPoint)p {
    UIEdgeInsets s = self.view.safeAreaInsets; CGRect b = self.view.bounds;
    p.x = MIN(MAX(p.x, 28 + s.left), b.size.width - 28 - s.right);
    p.y = MIN(MAX(p.y, 28 + s.top), b.size.height - 28 - s.bottom);
    return p;
}
- (void)dragFab:(UIPanGestureRecognizer*)g {
    CGPoint t = [g translationInView:self.view];
    if (g.state == UIGestureRecognizerStateChanged) {
        _fab.center = [self clamp:CGPointMake(_fab.center.x + t.x, _fab.center.y + t.y)];
        [g setTranslation:CGPointZero inView:self.view];
    } else if (g.state == UIGestureRecognizerStateEnded) {
        CGRect b = self.view.bounds; UIEdgeInsets s = self.view.safeAreaInsets;
        CGPoint c = _fab.center;
        c.x = c.x < b.size.width / 2 ? 34 + s.left : b.size.width - 34 - s.right;
        [UIView animateWithDuration:0.25 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0 options:0
                         animations:^{ self->_fab.center = c; } completion:nil];
        NSUserDefaults* d = NSUserDefaults.standardUserDefaults;
        [d setDouble:c.x forKey:kFabX]; [d setDouble:c.y forKey:kFabY];
    }
}
- (void)togglePanel {
    _open = !_open;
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
            scene = (UIWindowScene*)s; break;
        }
    }
    if (!scene) return;
    RegisterAllModules();
    gWindow = [[PassWindow alloc] initWithWindowScene:scene];
    gWindow.windowLevel = UIWindowLevelAlert + 1;
    gWindow.backgroundColor = UIColor.clearColor;
    gWindow.rootViewController = [OverlayVC new];
    gWindow.hidden = NO;
}
__attribute__((constructor)) static void GlacierClient2Init(void) {
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                    object:nil queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification*) { Install(); }];
}
