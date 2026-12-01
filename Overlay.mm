// Glacier Client overlay. Build with the iOS 26 SDK (UIGlassEffect); older OS versions fall back to blur.
// Layout: one glass card per category, no backing panel, soft colored glows behind the cards.
//
// This overlay no longer reads game memory or needs build-dependent offsets: every module it shows is
// fetched live from the ProtoHax relay's RemoteControl HTTP API (GET /state, POST /toggle, POST /value)
// described in protohax-pvp/src/.../remote/RemoteControl.kt. BuildConfig.h is unused now and can be
// deleted from the repo; this file no longer includes it.
#import <UIKit/UIKit.h>

#include <algorithm>
#include <cmath>
#include <map>
#include <mutex>
#include <string>
#include <vector>

static NSString* const kFabX    = @"gc.fab.x";
static NSString* const kFabY    = @"gc.fab.y";
static NSString* const kAccent  = @"gc.accent";
static NSString* const kHost    = @"gc.relay.host";
static NSString* const kPort    = @"gc.relay.port";
static NSString* const kToken   = @"gc.relay.token";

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

// ------------------------------------------------------------------ remote module model
// Mirrors RemoteControl.kt's JSON shapes. Nothing here is a game value: it is whatever the relay reports.
struct RemoteValue {
    std::string name;
    std::string type;  // "bool" | "float" | "int" | "range" | "list" | "string" | "unsupported"
    bool boolVal = false;
    float floatVal = 0, minVal = 0, maxVal = 1;
    int intVal = 0, intMin = 0, intMax = 0;
    int rangeMin = 0, rangeMax = 0;
    std::string listVal;
    std::vector<std::string> options;
    bool visible = true;
};
struct RemoteModule {
    std::string name;
    std::string category;  // "Combat" | "Movement" | "Player" | "Render" | "Other", from CheatCategory
    bool state = false;
    bool canToggle = true;
    std::vector<RemoteValue> values;
};

// ------------------------------------------------------------------ relay client
@interface RelayClient : NSObject
@property(nonatomic, copy) NSString* host;
@property(nonatomic, assign) NSInteger port;
@property(nonatomic, copy) NSString* token;
@property(nonatomic, readonly) BOOL connected;
@property(nonatomic, copy, nullable) NSString* lastError;
- (void)start;
- (void)stop;
- (std::vector<RemoteModule>)snapshot;
- (void)toggleModule:(NSString*)name state:(BOOL)state;
- (void)setValue:(NSString*)moduleName valueName:(NSString*)valueName number:(double)number;
- (void)setValue:(NSString*)moduleName valueName:(NSString*)valueName string:(NSString*)string;
- (void)setValue:(NSString*)moduleName valueName:(NSString*)valueName rangeMin:(int)lo max:(int)hi;
@end

@implementation RelayClient {
    NSURLSession* _session;
    NSTimer* _timer;
    std::mutex _mutex;
    std::vector<RemoteModule> _modules;
}

- (instancetype)init {
    if ((self = [super init])) {
        NSURLSessionConfiguration* cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = 3.0;
        _session = [NSURLSession sessionWithConfiguration:cfg];
    }
    return self;
}

- (NSString*)baseURL { return [NSString stringWithFormat:@"http://%@:%ld", self.host ?: @"", (long)self.port]; }

- (NSMutableURLRequest*)requestFor:(NSString*)path {
    NSURL* url = [NSURL URLWithString:[self.baseURL stringByAppendingString:path]];
    NSMutableURLRequest* r = [NSMutableURLRequest requestWithURL:url];
    [r setValue:self.token ?: @"" forHTTPHeaderField:@"X-Token"];
    return r;
}

- (void)start {
    [self stop];
    [self poll];
    _timer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer* t) { [self poll]; }];
}
- (void)stop {
    [_timer invalidate];
    _timer = nil;
}

- (void)poll {
    NSMutableURLRequest* req = [self requestFor:@"/state"];
    [[_session dataTaskWithRequest:req completionHandler:^(NSData* data, NSURLResponse* resp, NSError* err) {
        if (err) { self->_connected = NO; self.lastError = err.localizedDescription; return; }
        NSInteger code = [(NSHTTPURLResponse*)resp statusCode];
        NSDictionary* json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (code != 200 || ![json isKindOfClass:NSDictionary.class]) {
            self->_connected = NO;
            NSString* e = [json isKindOfClass:NSDictionary.class] ? json[@"error"] : nil;
            self.lastError = e ?: [NSString stringWithFormat:@"HTTP %ld", (long)code];
            return;
        }
        std::vector<RemoteModule> parsed;
        for (NSDictionary* md in json[@"modules"] ?: @[]) {
            if (![md isKindOfClass:NSDictionary.class]) continue;
            RemoteModule m;
            m.name = [md[@"name"] ?: @"" UTF8String];
            m.category = [md[@"category"] ?: @"" UTF8String];
            m.state = [md[@"state"] boolValue];
            m.canToggle = md[@"canToggle"] == nil || [md[@"canToggle"] boolValue];
            for (NSDictionary* vd in md[@"values"] ?: @[]) {
                if (![vd isKindOfClass:NSDictionary.class]) continue;
                RemoteValue v;
                v.name = [vd[@"name"] ?: @"" UTF8String];
                v.type = [vd[@"type"] ?: @"" UTF8String];
                v.visible = vd[@"visible"] == nil || [vd[@"visible"] boolValue];
                if (v.type == "bool") v.boolVal = [vd[@"value"] boolValue];
                else if (v.type == "float") {
                    v.floatVal = [vd[@"value"] floatValue]; v.minVal = [vd[@"min"] floatValue]; v.maxVal = [vd[@"max"] floatValue];
                } else if (v.type == "int") {
                    v.intVal = [vd[@"value"] intValue]; v.intMin = [vd[@"min"] intValue]; v.intMax = [vd[@"max"] intValue];
                } else if (v.type == "range") {
                    NSDictionary* rv = vd[@"value"];
                    v.rangeMin = [rv[@"min"] intValue]; v.rangeMax = [rv[@"max"] intValue];
                    v.intMin = [vd[@"min"] intValue]; v.intMax = [vd[@"max"] intValue];
                } else if (v.type == "list") {
                    v.listVal = [vd[@"value"] ?: @"" UTF8String];
                    for (NSString* o in vd[@"options"] ?: @[]) v.options.push_back([o UTF8String]);
                } else if (v.type == "string") {
                    v.listVal = [vd[@"value"] ?: @"" UTF8String];
                }
                m.values.push_back(v);
            }
            parsed.push_back(m);
        }
        {
            std::lock_guard<std::mutex> lock(self->_mutex);
            self->_modules = parsed;
        }
        self->_connected = YES;
        self.lastError = nil;
    }] resume];
}

- (std::vector<RemoteModule>)snapshot {
    std::lock_guard<std::mutex> lock(_mutex);
    return _modules;
}

- (void)postPath:(NSString*)path body:(NSDictionary*)body {
    NSMutableURLRequest* req = [self requestFor:path];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    [[_session dataTaskWithRequest:req completionHandler:^(NSData* d, NSURLResponse* r, NSError* e) {
        if (!e) [self poll];  // refresh the real state right after a change lands
    }] resume];
}

- (void)toggleModule:(NSString*)name state:(BOOL)state {
    [self postPath:@"/toggle" body:@{@"module": name, @"state": @(state)}];
}
- (void)setValue:(NSString*)moduleName valueName:(NSString*)valueName number:(double)number {
    [self postPath:@"/value" body:@{@"module": moduleName, @"name": valueName, @"set": @(number)}];
}
- (void)setValue:(NSString*)moduleName valueName:(NSString*)valueName string:(NSString*)string {
    [self postPath:@"/value" body:@{@"module": moduleName, @"name": valueName, @"set": string}];
}
- (void)setValue:(NSString*)moduleName valueName:(NSString*)valueName rangeMin:(int)lo max:(int)hi {
    [self postPath:@"/value" body:@{@"module": moduleName, @"name": valueName, @"set": @{@"min": @(lo), @"max": @(hi)}}];
}
@end

static RelayClient* gRelay;

// ------------------------------------------------------------------ setting widgets
static void StyleChip(UIButton* b, BOOL on) {
    b.backgroundColor = on ? Accent() : [UIColor colorWithWhite:1 alpha:0.10];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
}

static UIView* MakeFloatSetting(NSString* moduleName, const RemoteValue& v, CGFloat w) {
    UIView* view = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 52)];
    UILabel* n = [[UILabel alloc] initWithFrame:CGRectMake(16, 4, w - 90, 20)];
    n.text = @(v.name.c_str());
    n.font = [UIFont systemFontOfSize:13];
    n.textColor = [UIColor colorWithWhite:1 alpha:0.85];
    UILabel* val = [[UILabel alloc] initWithFrame:CGRectMake(w - 76, 4, 60, 20)];
    val.textAlignment = NSTextAlignmentRight;
    val.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightRegular];
    val.textColor = [UIColor colorWithWhite:1 alpha:0.85];
    val.text = [NSString stringWithFormat:@"%.2f", v.floatVal];
    UISlider* sl = [[UISlider alloc] initWithFrame:CGRectMake(14, 26, w - 28, 22)];
    sl.minimumValue = v.minVal;
    sl.maximumValue = v.maxVal;
    sl.value = v.floatVal;
    sl.minimumTrackTintColor = Accent();
    sl.maximumTrackTintColor = [UIColor colorWithWhite:1 alpha:0.2];
    sl.thumbTintColor = UIColor.whiteColor;
    NSString* vName = @(v.name.c_str());
    [sl addAction:[UIAction actionWithHandler:^(UIAction* a) {
        float x = ((UISlider*)a.sender).value;
        val.text = [NSString stringWithFormat:@"%.2f", x];
        [gRelay setValue:moduleName valueName:vName number:x];
    }] forControlEvents:UIControlEventValueChanged];
    [view addSubview:n]; [view addSubview:val]; [view addSubview:sl];
    return view;
}

static UIView* MakeIntSetting(NSString* moduleName, const RemoteValue& v, CGFloat w) {
    UIView* view = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 52)];
    UILabel* n = [[UILabel alloc] initWithFrame:CGRectMake(16, 4, w - 90, 20)];
    n.text = @(v.name.c_str());
    n.font = [UIFont systemFontOfSize:13];
    n.textColor = [UIColor colorWithWhite:1 alpha:0.85];
    UILabel* val = [[UILabel alloc] initWithFrame:CGRectMake(w - 76, 4, 60, 20)];
    val.textAlignment = NSTextAlignmentRight;
    val.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightRegular];
    val.textColor = [UIColor colorWithWhite:1 alpha:0.85];
    val.text = [NSString stringWithFormat:@"%d", v.intVal];
    UISlider* sl = [[UISlider alloc] initWithFrame:CGRectMake(14, 26, w - 28, 22)];
    sl.minimumValue = v.intMin;
    sl.maximumValue = v.intMax;
    sl.value = v.intVal;
    sl.minimumTrackTintColor = Accent();
    sl.maximumTrackTintColor = [UIColor colorWithWhite:1 alpha:0.2];
    sl.thumbTintColor = UIColor.whiteColor;
    NSString* vName = @(v.name.c_str());
    [sl addAction:[UIAction actionWithHandler:^(UIAction* a) {
        int x = (int)std::round(((UISlider*)a.sender).value);
        val.text = [NSString stringWithFormat:@"%d", x];
        [gRelay setValue:moduleName valueName:vName number:x];
    }] forControlEvents:UIControlEventValueChanged];
    [view addSubview:n]; [view addSubview:val]; [view addSubview:sl];
    return view;
}

static UIView* MakeBoolSetting(NSString* moduleName, const RemoteValue& v, CGFloat w) {
    UIView* view = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 32)];
    UILabel* n = [[UILabel alloc] initWithFrame:CGRectMake(16, 0, w - 70, 32)];
    n.text = @(v.name.c_str());
    n.font = [UIFont systemFontOfSize:13];
    n.textColor = [UIColor colorWithWhite:1 alpha:0.85];
    UISwitch* sw = [UISwitch new];
    sw.transform = CGAffineTransformMakeScale(0.7, 0.7);
    sw.center = CGPointMake(w - 32, 16);
    sw.onTintColor = Accent();
    sw.on = v.boolVal;
    NSString* vName = @(v.name.c_str());
    [sw addAction:[UIAction actionWithHandler:^(UIAction* a) {
        [gRelay setValue:moduleName valueName:vName number:((UISwitch*)a.sender).isOn ? 1 : 0];
    }] forControlEvents:UIControlEventValueChanged];
    [view addSubview:n]; [view addSubview:sw];
    return view;
}

static UIView* MakeListSetting(NSString* moduleName, const RemoteValue& v, CGFloat w) {
    CGFloat x = 16, y = 5, lineH = 28, rowW = w - 32;
    NSMutableArray* buttons = [NSMutableArray array];
    NSString* vName = @(v.name.c_str());
    for (size_t i = 0; i < v.options.size(); ++i) {
        UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
        [b setTitle:@(v.options[i].c_str()) forState:UIControlStateNormal];
        [b sizeToFit];
        CGFloat bw = b.bounds.size.width + 20;  // extra width stands in for the old left/right padding
        if (x + bw > 16 + rowW && x > 16) { x = 16; y += lineH + 4; }
        b.frame = CGRectMake(x, y, bw, 26);
        b.layer.cornerRadius = 9;
        b.tag = (NSInteger)i;
        StyleChip(b, v.options[i] == v.listVal);
        [buttons addObject:b];
        x += bw + 6;
    }
    UIView* view = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, y + lineH + 6)];
    for (NSUInteger i = 0; i < buttons.count; ++i) {
        UIButton* b = buttons[i];
        [b addAction:[UIAction actionWithHandler:^(UIAction* a) {
            UIButton* me = (UIButton*)a.sender;
            [gRelay setValue:moduleName valueName:vName string:[me titleForState:UIControlStateNormal]];
            for (UIButton* sibling in buttons) StyleChip(sibling, sibling == me);
        }] forControlEvents:UIControlEventTouchUpInside];
        [view addSubview:b];
    }
    return view;
}

static UIView* MakeSettingView(NSString* moduleName, const RemoteValue& v, CGFloat w) {
    if (v.type == "float") return MakeFloatSetting(moduleName, v, w);
    if (v.type == "int") return MakeIntSetting(moduleName, v, w);
    if (v.type == "bool") return MakeBoolSetting(moduleName, v, w);
    if (v.type == "list") return MakeListSetting(moduleName, v, w);
    return [[UIView alloc] initWithFrame:CGRectZero];  // range/string settings aren't surfaced in the UI yet
}

static UIView* MakeModuleRow(const RemoteModule& m, CGFloat w, void (^reload)(void)) {
    UIView* row = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 38)];
    NSString* key = @(m.name.c_str());
    BOOL open = [gExpanded containsObject:key];
    BOOL hasSettings = !m.values.empty();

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
    l.textColor = [UIColor colorWithWhite:1 alpha:m.canToggle ? 0.95 : 0.4];
    [l sizeToFit];
    l.frame = CGRectMake(16, 0, MIN(l.bounds.size.width, w - 110), 38);
    [row addSubview:l];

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
    sw.on = m.state;
    sw.enabled = m.canToggle;
    [sw addAction:[UIAction actionWithHandler:^(UIAction* a) {
        [gRelay toggleModule:key state:((UISwitch*)a.sender).isOn];
    }] forControlEvents:UIControlEventValueChanged];
    [row addSubview:sw];
    return row;
}

static CGFloat BuildModuleRows(UIView* host, CGFloat w, NSString* category, void (^reload)(void)) {
    CGFloat y = 6;
    std::vector<RemoteModule> snapshot = [gRelay snapshot];
    bool any = false;
    for (const RemoteModule& m : snapshot) {
        if (![category isEqualToString:@(m.category.c_str())]) continue;
        any = true;
        UIView* r = MakeModuleRow(m, w, reload);
        r.frame = CGRectMake(0, y, w, 38);
        [host addSubview:r];
        y += 38;
        if ([gExpanded containsObject:@(m.name.c_str())]) {
            for (const RemoteValue& v : m.values) {
                if (!v.visible) continue;
                NSString* mName = @(m.name.c_str());
                UIView* sv = MakeSettingView(mName, v, w);
                if (sv.bounds.size.height <= 0) continue;
                sv.frame = CGRectMake(0, y, w, sv.bounds.size.height);
                [host addSubview:sv];
                y += sv.bounds.size.height;
            }
        }
    }
    if (!any) {
        UILabel* l = [[UILabel alloc] initWithFrame:CGRectMake(16, y, w - 32, 40)];
        l.numberOfLines = 0;
        l.font = [UIFont systemFontOfSize:13];
        l.textColor = [UIColor colorWithWhite:1 alpha:0.5];
        l.text = gRelay.connected ? @"The relay reports no modules in this category."
                                   : @"Not connected to the relay. Open the Connection card.";
        [host addSubview:l];
        y += 46;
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
    NSString* _hostField;
    NSString* _portField;
    NSString* _tokenField;
    CGFloat _colW, _maxH;
    BOOL _open, _fabPlaced;
    NSTimer* _refreshTimer;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    gExpanded = [NSMutableSet set];
    gAccentIndex = [NSUserDefaults.standardUserDefaults integerForKey:kAccent];
    _cards = [NSMutableArray array];

    NSUserDefaults* d = NSUserDefaults.standardUserDefaults;
    _hostField = [d stringForKey:kHost] ?: @"";
    _portField = [d objectForKey:kPort] ? [NSString stringWithFormat:@"%ld", (long)[d integerForKey:kPort]] : @"19140";
    _tokenField = [d stringForKey:kToken] ?: @"";

    gRelay = [RelayClient new];
    gRelay.host = _hostField;
    gRelay.port = _portField.integerValue;
    gRelay.token = _tokenField;
    if (_hostField.length > 0) [gRelay start];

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

    // While the menu is open, pull the relay's module list into the cards every second.
    _refreshTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer* t) {
        if (self->_open) { [self reloadAll]; [self refreshStatus]; }
    }];
}

- (void)applyGlowColors {
    NSArray<UIColor*>* c = @[[Accent() colorWithAlphaComponent:0.55],
                             [UIColor colorWithRed:0.20 green:0.55 blue:0.85 alpha:0.40],
                             [UIColor colorWithRed:0.45 green:0.30 blue:0.90 alpha:0.35]];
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
    if (!gRelay.connected) {
        _status.text = [NSString stringWithFormat:@"Glacier Client | relay: not connected%@",
            gRelay.lastError ? [@" — " stringByAppendingString:gRelay.lastError] : @""];
        return;
    }
    size_t count = [gRelay snapshot].size();
    _status.text = [NSString stringWithFormat:@"Glacier Client | relay connected | %zu modules", count];
}

- (CGFloat)buildConnection:(UIView*)host width:(CGFloat)w {
    __weak OverlayVC* ws = self;
    CGFloat y = 10;

    UIView* (^field)(NSString*, NSString*, void (^)(NSString*)) = ^(NSString* placeholder, NSString* text, void (^onChange)(NSString*)) {
        UITextField* f = [[UITextField alloc] initWithFrame:CGRectMake(12, 0, w - 24, 42)];
        f.backgroundColor = [UIColor colorWithWhite:0 alpha:0.28];
        f.layer.cornerRadius = 12;
        f.layer.borderWidth = 0.5;
        f.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.18].CGColor;
        f.textColor = UIColor.whiteColor;
        f.font = [UIFont systemFontOfSize:14];
        f.attributedPlaceholder = [[NSAttributedString alloc] initWithString:placeholder
            attributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:1 alpha:0.45]}];
        f.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 12, 1)];
        f.leftViewMode = UITextFieldViewModeAlways;
        f.autocorrectionType = UITextAutocorrectionTypeNo;
        f.autocapitalizationType = UITextAutocapitalizationTypeNone;
        f.returnKeyType = UIReturnKeyDone;
        f.text = text;
        f.delegate = ws;
        [f addAction:[UIAction actionWithHandler:^(UIAction* a) { onChange(((UITextField*)a.sender).text ?: @""); }]
            forControlEvents:UIControlEventEditingChanged];
        return (UIView*)f;
    };

    UIView* hostField = field(@"Relay host or IP, e.g. 192.168.1.20", _hostField, ^(NSString* t) { OverlayVC* s = ws; if (s) s->_hostField = t; });
    hostField.frame = CGRectMake(12, y, w - 24, 42);
    [host addSubview:hostField];
    y += 50;

    UIView* portField = field(@"Port (default 19140)", _portField, ^(NSString* t) { OverlayVC* s = ws; if (s) s->_portField = t; });
    portField.frame = CGRectMake(12, y, w - 24, 42);
    [host addSubview:portField];
    y += 50;

    UIView* tokenField = field(@"Token (printed by the relay on start)", _tokenField, ^(NSString* t) { OverlayVC* s = ws; if (s) s->_tokenField = t; });
    tokenField.frame = CGRectMake(12, y, w - 24, 42);
    [host addSubview:tokenField];
    y += 50;

    UIButton* connect = [UIButton buttonWithType:UIButtonTypeCustom];
    connect.frame = CGRectMake(12, y, w - 24, 42);
    connect.backgroundColor = Accent();
    connect.layer.cornerRadius = 12;
    connect.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    [connect setTitle:@"Connect" forState:UIControlStateNormal];
    [connect addAction:[UIAction actionWithHandler:^(UIAction*) {
        OverlayVC* s = ws; if (!s) return;
        NSUserDefaults* d = NSUserDefaults.standardUserDefaults;
        [d setObject:s->_hostField forKey:kHost];
        [d setInteger:s->_portField.integerValue forKey:kPort];
        [d setObject:s->_tokenField forKey:kToken];
        gRelay.host = s->_hostField;
        gRelay.port = s->_portField.integerValue > 0 ? s->_portField.integerValue : 19140;
        gRelay.token = s->_tokenField;
        [gRelay start];
        [s setStatus:@"Connecting…"];
        [s reloadAll];
    }] forControlEvents:UIControlEventTouchUpInside];
    [host addSubview:connect];
    y += 50;

    UILabel* hint = [[UILabel alloc] initWithFrame:CGRectMake(16, y, w - 32, 60)];
    hint.numberOfLines = 0;
    hint.font = [UIFont systemFontOfSize:12];
    hint.textColor = [UIColor colorWithWhite:1 alpha:0.55];
    hint.text = @"Run the relay on your PC, then put its LAN IP, its port (default 19140) and the token it "
                 "prints on start here. The iPad and the PC need to be on the same network.";
    [host addSubview:hint];
    y += 64;

    UIButton* prim = [UIButton buttonWithType:UIButtonTypeCustom];
    prim.frame = CGRectMake(0, y, w, 40);
    UILabel* pl = [[UILabel alloc] initWithFrame:CGRectMake(16, 0, 120, 40)];
    pl.text = @"Accent";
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
    // These titles match the relay's CheatCategory.choiceName values exactly.
    NSArray* titles = @[@"Combat", @"Movement", @"Player", @"Render", @"Other", @"Connection"];
    NSArray* symbols = @[@"flame", @"figure.walk", @"person", @"eye", @"sparkles", @"antenna.radiowaves.left.and.right"];
    __weak OverlayVC* ws = self;
    const CGFloat pad = 16, gap = 12;
    for (NSUInteger i = 0; i < titles.count; ++i) {
        __block __weak CardView* weakCard = nil;
        CGFloat (^builder)(UIView*, CGFloat);
        if (i < 5) {
            NSString* category = titles[i];
            builder = ^CGFloat(UIView* host, CGFloat w) {
                return BuildModuleRows(host, w, category, ^{ [weakCard reload]; });
            };
        } else {
            builder = ^CGFloat(UIView* host, CGFloat w) { return [ws buildConnection:host width:w]; };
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
